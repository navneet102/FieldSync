'use strict';

require('dotenv').config();
const { v4: uuidv4 } = require('uuid');
const { withTransaction, pool } = require('./db');

async function seed() {
  const sampleIncidents = [
    {
      id: '11111111-1111-4111-8111-111111111101',
      team_id: 'team_1',
      title: 'HVAC compressor rattling on Roof Unit B',
      description:
        'Intermittent vibration reported by facilities manager after overnight chill cycle.',
      priority: 'high',
      status: 'open',
      assignee: 'user_a',
    },
    {
      id: '11111111-1111-4111-8111-111111111102',
      team_id: 'team_1',
      title: 'Backup generator transfer switch fault',
      description:
        'Weekly self-test logged fault code E-14 on automatic transfer panel.',
      priority: 'critical',
      status: 'in_progress',
      assignee: 'user_b',
    },
    {
      id: '11111111-1111-4111-8111-111111111103',
      team_id: 'team_1',
      title: 'Loading dock bay 3 sensor misaligned',
      description:
        'Safety beam trips sporadically when roll-up door nears closed position.',
      priority: 'low',
      status: 'open',
      assignee: null,
    },
  ];

  await withTransaction(async (client) => {
    await client.query('SELECT pg_advisory_xact_lock(hashtext($1))', ['team_1']);
    for (const inc of sampleIncidents) {
      await client.query(
        `INSERT INTO incidents (
          id, team_id, title, description, priority, status, assignee, seq
        ) VALUES ($1, $2, $3, $4, $5, $6, $7, nextval('sync_seq'))
        ON CONFLICT (id) DO NOTHING`,
        [
          inc.id,
          inc.team_id,
          inc.title,
          inc.description,
          inc.priority,
          inc.status,
          inc.assignee,
        ]
      );
    }

    await client.query(
      `INSERT INTO comments (id, incident_id, team_id, author, body, seq)
       VALUES ($1, $2, 'team_1', 'user_a', 'Dispatched with vibration analyzer.', nextval('sync_seq'))
       ON CONFLICT (id) DO NOTHING`,
      [uuidv4(), sampleIncidents[0].id]
    );
  });

  console.log('[seed] Sample FieldSync incidents ready.');
  await pool.end();
}

seed().catch((err) => {
  console.error('[seed] Failed:', err);
  process.exit(1);
});
