'use strict';

const {
  EDITABLE_INCIDENT_FIELDS,
  FIELD_VERSION_MAP,
  validateStatusTransition,
  validatePriority,
  normalizeValue,
} = require('./syncLogic');

function sortOpsChronologically(ops) {
  return ops
    .map((op, index) => ({ op, index }))
    .sort((a, b) => {
      const tA = a.op.created_at ? Date.parse(a.op.created_at) : 0;
      const tB = b.op.created_at ? Date.parse(b.op.created_at) : 0;
      if (Number.isFinite(tA) && Number.isFinite(tB) && tA !== tB) {
        return tA - tB;
      }
      return a.index - b.index;
    })
    .map(({ op }) => op);
}

function chainKey(entityId, fieldName) {
  return `${entityId}::${fieldName}`;
}

/**
 * Processes a batch of client outbox operations inside an active PostgreSQL transaction.
 * Acquires a team-scoped advisory transaction lock to serialize writes and eliminate
 * sequence visibility gaps for cursor-based pulls.
 */
async function processPushBatch(client, { teamId, userId, ops }) {
  if (!teamId || !userId) {
    throw new Error('teamId and userId are required');
  }
  if (!Array.isArray(ops)) {
    throw new Error('ops must be an array');
  }

  // Serialize writes per team within this transaction
  await client.query('SELECT pg_advisory_xact_lock(hashtext($1))', [teamId]);

  const orderedOps = sortOpsChronologically(ops);
  const results = [];

  // Tracks effective client base version progression inside the same batch
  // so chained offline edits from the same client do not self-conflict.
  const chainServerVersion = new Map();

  for (const op of orderedOps) {
    const opId = op.op_id;
    if (!opId) {
      results.push({
        op_id: null,
        status: 'rejected',
        error_reason: 'Missing op_id',
        conflicts: [],
      });
      continue;
    }

    // 1. Idempotency check
    const existingOp = await client.query(
      'SELECT result FROM processed_ops WHERE op_id = $1',
      [opId]
    );
    if (existingOp.rowCount > 0) {
      results.push(existingOp.rows[0].result);
      continue;
    }

    let result;
    try {
      if (op.entity_type === 'comment') {
        result = await applyCommentOp(client, { teamId, userId, op });
      } else if (op.entity_type === 'incident') {
        result = await applyIncidentOp(client, {
          teamId,
          op,
          chainServerVersion,
        });
      } else {
        result = {
          op_id: opId,
          status: 'rejected',
          error_reason: `Unsupported entity_type "${op.entity_type}"`,
          conflicts: [],
        };
      }
    } catch (err) {
      result = {
        op_id: opId,
        status: 'rejected',
        error_reason: err.message || 'Operation failed',
        conflicts: [],
      };
    }

    await client.query(
      `INSERT INTO processed_ops (op_id, team_id, user_id, result)
       VALUES ($1, $2, $3, $4::jsonb)
       ON CONFLICT (op_id) DO NOTHING`,
      [opId, teamId, userId, JSON.stringify(result)]
    );

    results.push(result);
  }

  return results;
}

async function applyCommentOp(client, { teamId, userId, op }) {
  const { op_id: opId, op_type: opType, entity_id: entityId } = op;
  const fields = op.changed_fields || {};

  if (opType !== 'create') {
    return {
      op_id: opId,
      status: 'rejected',
      error_reason: 'Comments are append-only and only support create operations.',
      conflicts: [],
    };
  }

  const incidentId = fields.incident_id;
  const body = (fields.body ?? '').toString();
  const author = (fields.author ?? userId).toString();
  const createdAt = fields.created_at || op.created_at || new Date().toISOString();

  if (!incidentId) {
    return {
      op_id: opId,
      status: 'rejected',
      error_reason: 'Comment is missing incident_id.',
      conflicts: [],
    };
  }

  if (!body.trim()) {
    return {
      op_id: opId,
      status: 'rejected',
      error_reason: 'Comment body cannot be empty.',
      conflicts: [],
    };
  }

  const insertRes = await client.query(
    `INSERT INTO comments (id, incident_id, team_id, author, body, created_at, seq)
     VALUES ($1, $2, $3, $4, $5, $6, nextval('sync_seq'))
     ON CONFLICT (id) DO NOTHING
     RETURNING seq`,
    [entityId, incidentId, teamId, author, body, createdAt]
  );

  const seq = insertRes.rowCount > 0 ? Number(insertRes.rows[0].seq) : null;

  return {
    op_id: opId,
    status: 'applied',
    applied_fields: { incident_id: incidentId, author, body },
    new_versions: {},
    conflicts: [],
    error_reason: null,
    seq,
  };
}

async function applyIncidentOp(client, { teamId, op, chainServerVersion }) {
  const { op_id: opId, op_type: opType, entity_id: entityId } = op;
  const changedFields = op.changed_fields || {};
  const baseVersions = op.base_versions || {};

  if (opType === 'create') {
    const title = (changedFields.title ?? '').toString().trim();
    const description = (changedFields.description ?? '').toString();
    const priority = changedFields.priority ?? 'medium';
    const status = changedFields.status ?? 'open';
    const assignee = normalizeValue(changedFields.assignee);
    const createdAt =
      changedFields.created_at || op.created_at || new Date().toISOString();

    if (!title) {
      return {
        op_id: opId,
        status: 'rejected',
        error_reason: 'Incident title cannot be empty.',
        conflicts: [],
      };
    }

    const pCheck = validatePriority(priority);
    if (!pCheck.valid) {
      return {
        op_id: opId,
        status: 'rejected',
        error_reason: pCheck.reason,
        conflicts: [],
      };
    }

    const sCheck = validateStatusTransition('open', status);
    if (!sCheck.valid && status !== 'open') {
      return {
        op_id: opId,
        status: 'rejected',
        error_reason: `New incidents must start at "open" or "in_progress" (got "${status}").`,
        conflicts: [],
      };
    }

    const insertRes = await client.query(
      `INSERT INTO incidents (
        id, team_id, title, description, priority, status, assignee,
        is_deleted, created_at, updated_at,
        title_ver, description_ver, priority_ver, status_ver, assignee_ver, delete_ver,
        seq
      )
      VALUES ($1, $2, $3, $4, $5, $6, $7, FALSE, $8, $8, 1, 1, 1, 1, 1, 1, nextval('sync_seq'))
      ON CONFLICT (id) DO NOTHING
      RETURNING seq, title_ver, description_ver, priority_ver, status_ver, assignee_ver, delete_ver`,
      [entityId, teamId, title, description, priority, status, assignee, createdAt]
    );

    if (insertRes.rowCount > 0) {
      const row = insertRes.rows[0];
      for (const [field, verCol] of Object.entries(FIELD_VERSION_MAP)) {
        chainServerVersion.set(chainKey(entityId, field), {
          lastEmittedVersion: Number(row[verCol]),
          acceptedBase: Number(row[verCol]),
        });
      }
      return {
        op_id: opId,
        status: 'applied',
        applied_fields: { title, description, priority, status, assignee },
        new_versions: {
          title_ver: Number(row.title_ver),
          description_ver: Number(row.description_ver),
          priority_ver: Number(row.priority_ver),
          status_ver: Number(row.status_ver),
          assignee_ver: Number(row.assignee_ver),
          delete_ver: Number(row.delete_ver),
        },
        conflicts: [],
        error_reason: null,
        seq: Number(row.seq),
      };
    }

    // Already created earlier (idempotent create)
    const existing = await client.query(
      'SELECT seq, title_ver, description_ver, priority_ver, status_ver, assignee_ver, delete_ver FROM incidents WHERE id = $1 AND team_id = $2',
      [entityId, teamId]
    );
    const row = existing.rows[0];
    return {
      op_id: opId,
      status: 'applied',
      applied_fields: {},
      new_versions: row
        ? {
            title_ver: Number(row.title_ver),
            description_ver: Number(row.description_ver),
            priority_ver: Number(row.priority_ver),
            status_ver: Number(row.status_ver),
            assignee_ver: Number(row.assignee_ver),
            delete_ver: Number(row.delete_ver),
          }
        : {},
      conflicts: [],
      error_reason: null,
      seq: row ? Number(row.seq) : null,
    };
  }

  // Load current row for update / delete
  const currentRes = await client.query(
    'SELECT * FROM incidents WHERE id = $1 AND team_id = $2',
    [entityId, teamId]
  );
  if (currentRes.rowCount === 0) {
    return {
      op_id: opId,
      status: 'rejected',
      error_reason: `Incident ${entityId} not found for team ${teamId}.`,
      conflicts: [],
    };
  }

  const current = currentRes.rows[0];

  if (opType === 'delete') {
    if (current.is_deleted) {
      return {
        op_id: opId,
        status: 'applied',
        applied_fields: { is_deleted: true },
        new_versions: { delete_ver: Number(current.delete_ver) },
        conflicts: [],
        error_reason: null,
        seq: Number(current.seq),
      };
    }

    const currentDeleteVer = Number(current.delete_ver);
    const rawBase =
      baseVersions.delete_ver !== undefined
        ? Number(baseVersions.delete_ver)
        : currentDeleteVer;
    const newDeleteVer = currentDeleteVer + 1;

    const key = chainKey(entityId, 'is_deleted');
    const chain = chainServerVersion.get(key);
    const versionMatches =
      rawBase === currentDeleteVer ||
      (chain && chain.lastEmittedVersion === currentDeleteVer && rawBase >= chain.acceptedBase);

    if (!versionMatches) {
      return {
        op_id: opId,
        status: 'conflict',
        applied_fields: {},
        new_versions: {},
        conflicts: [
          {
            field_name: 'is_deleted',
            local_value: 'true',
            server_value: String(current.is_deleted),
            server_version: currentDeleteVer,
          },
        ],
        error_reason: null,
        seq: Number(current.seq),
      };
    }

    const delRes = await client.query(
      `UPDATE incidents
       SET is_deleted = TRUE,
           deleted_at = NOW(),
           updated_at = NOW(),
           delete_ver = $1,
           seq = nextval('sync_seq')
       WHERE id = $2 AND team_id = $3
       RETURNING seq, delete_ver`,
      [newDeleteVer, entityId, teamId]
    );

    chainServerVersion.set(key, {
      lastEmittedVersion: newDeleteVer,
      acceptedBase: rawBase,
    });

    return {
      op_id: opId,
      status: 'applied',
      applied_fields: { is_deleted: true },
      new_versions: { delete_ver: Number(delRes.rows[0].delete_ver) },
      conflicts: [],
      error_reason: null,
      seq: Number(delRes.rows[0].seq),
    };
  }

  if (opType === 'update') {
    const fieldsToProcess = Object.keys(changedFields).filter((f) =>
      EDITABLE_INCIDENT_FIELDS.includes(f)
    );

    if (fieldsToProcess.length === 0) {
      return {
        op_id: opId,
        status: 'applied',
        applied_fields: {},
        new_versions: {},
        conflicts: [],
        error_reason: null,
        seq: Number(current.seq),
      };
    }

    // Validate priority & status transition upfront before mutating
    if (Object.prototype.hasOwnProperty.call(changedFields, 'priority')) {
      const pCheck = validatePriority(changedFields.priority);
      if (!pCheck.valid) {
        return {
          op_id: opId,
          status: 'rejected',
          error_reason: pCheck.reason,
          conflicts: [],
        };
      }
    }

    if (Object.prototype.hasOwnProperty.call(changedFields, 'status')) {
      const sCheck = validateStatusTransition(
        current.status,
        changedFields.status
      );
      if (!sCheck.valid) {
        return {
          op_id: opId,
          status: 'rejected',
          error_reason: sCheck.reason,
          conflicts: [],
        };
      }
    }

    const appliedFields = {};
    const newVersions = {};
    const conflicts = [];
    const setClauses = [];
    const values = [];

    for (const field of fieldsToProcess) {
      const verCol = FIELD_VERSION_MAP[field];
      const serverVer = Number(current[verCol]);
      const serverVal = normalizeValue(current[field]);
      const localVal = normalizeValue(changedFields[field]);

      const rawBase =
        baseVersions[verCol] !== undefined
          ? Number(baseVersions[verCol])
          : baseVersions[field] !== undefined
          ? Number(baseVersions[field])
          : serverVer;

      // If values already match, converge cleanly without bumping version
      if (localVal === serverVal) {
        appliedFields[field] = serverVal;
        newVersions[verCol] = serverVer;
        continue;
      }

      const key = chainKey(entityId, field);
      const chain = chainServerVersion.get(key);
      const isChainedSameClient =
        Boolean(chain) &&
        chain.lastEmittedVersion === serverVer &&
        rawBase >= chain.acceptedBase;

      if (rawBase === serverVer || isChainedSameClient) {
        const nextVer = serverVer + 1;
        values.push(localVal);
        setClauses.push(`${field} = $${values.length}`);
        values.push(nextVer);
        setClauses.push(`${verCol} = $${values.length}`);

        appliedFields[field] = localVal;
        newVersions[verCol] = nextVer;

        chainServerVersion.set(key, {
          lastEmittedVersion: nextVer,
          acceptedBase: rawBase,
        });
      } else if (rawBase < serverVer) {
        conflicts.push({
          field_name: field,
          local_value: localVal === null ? '' : String(localVal),
          server_value: serverVal === null ? '' : String(serverVal),
          server_version: serverVer,
        });
      } else {
        // Client sent a base_version newer than server (rare recovery case)
        conflicts.push({
          field_name: field,
          local_value: localVal === null ? '' : String(localVal),
          server_value: serverVal === null ? '' : String(serverVal),
          server_version: serverVer,
        });
      }
    }

    let seq = Number(current.seq);
    if (setClauses.length > 0) {
      setClauses.push(`updated_at = NOW()`);
      setClauses.push(`seq = nextval('sync_seq')`);
      values.push(entityId, teamId);
      const sql = `UPDATE incidents
                   SET ${setClauses.join(', ')}
                   WHERE id = $${values.length - 1} AND team_id = $${values.length}
                   RETURNING seq`;
      const updRes = await client.query(sql, values);
      seq = Number(updRes.rows[0].seq);
    }

    const status = conflicts.length > 0 ? 'conflict' : 'applied';
    return {
      op_id: opId,
      status,
      applied_fields: appliedFields,
      new_versions: newVersions,
      conflicts,
      error_reason: null,
      seq,
    };
  }

  return {
    op_id: opId,
    status: 'rejected',
    error_reason: `Unsupported op_type "${opType}" for incident.`,
    conflicts: [],
  };
}

/**
 * Pulls all incidents and comments for a team strictly after `cursor`, ordered by `seq ASC`.
 */
async function pullChanges(client, { teamId, cursor = 0 }) {
  const safeCursor = Number.isFinite(Number(cursor)) ? Number(cursor) : 0;

  const incidentsRes = await client.query(
    `SELECT id, team_id, title, description, priority, status, assignee,
            is_deleted, deleted_at, created_at, updated_at,
            title_ver, description_ver, priority_ver, status_ver, assignee_ver, delete_ver,
            seq
     FROM incidents
     WHERE team_id = $1 AND seq > $2
     ORDER BY seq ASC`,
    [teamId, safeCursor]
  );

  const commentsRes = await client.query(
    `SELECT id, incident_id, team_id, author, body, created_at, seq
     FROM comments
     WHERE team_id = $1 AND seq > $2
     ORDER BY seq ASC`,
    [teamId, safeCursor]
  );

  let latestCursor = safeCursor;
  const incidents = incidentsRes.rows.map((r) => {
    const seq = Number(r.seq);
    if (seq > latestCursor) latestCursor = seq;
    return {
      ...r,
      title_ver: Number(r.title_ver),
      description_ver: Number(r.description_ver),
      priority_ver: Number(r.priority_ver),
      status_ver: Number(r.status_ver),
      assignee_ver: Number(r.assignee_ver),
      delete_ver: Number(r.delete_ver),
      seq,
    };
  });

  const comments = commentsRes.rows.map((r) => {
    const seq = Number(r.seq);
    if (seq > latestCursor) latestCursor = seq;
    return {
      ...r,
      seq,
    };
  });

  return {
    incidents,
    comments,
    latest_cursor: latestCursor,
  };
}

module.exports = {
  processPushBatch,
  pullChanges,
};
