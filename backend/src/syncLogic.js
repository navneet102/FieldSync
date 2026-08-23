'use strict';

const VALID_PRIORITIES = new Set(['low', 'medium', 'high', 'critical']);
const VALID_STATUSES = ['open', 'in_progress', 'resolved', 'closed'];
const STATUS_INDEX = Object.fromEntries(
  VALID_STATUSES.map((status, index) => [status, index])
);

const EDITABLE_INCIDENT_FIELDS = [
  'title',
  'description',
  'priority',
  'status',
  'assignee',
];

const FIELD_VERSION_MAP = {
  title: 'title_ver',
  description: 'description_ver',
  priority: 'priority_ver',
  status: 'status_ver',
  assignee: 'assignee_ver',
  is_deleted: 'delete_ver',
};

/**
 * Validates incident status transitions strictly:
 * open -> in_progress -> resolved -> closed (staying in the same status is allowed).
 * Any skipping forward or moving backward is rejected.
 */
function validateStatusTransition(fromStatus, toStatus) {
  if (!Object.prototype.hasOwnProperty.call(STATUS_INDEX, toStatus)) {
    return {
      valid: false,
      reason: `Invalid status value "${toStatus}". Allowed: ${VALID_STATUSES.join(', ')}.`,
    };
  }
  if (!Object.prototype.hasOwnProperty.call(STATUS_INDEX, fromStatus)) {
    return {
      valid: false,
      reason: `Unknown current status "${fromStatus}".`,
    };
  }

  const fromIdx = STATUS_INDEX[fromStatus];
  const toIdx = STATUS_INDEX[toStatus];

  if (toIdx === fromIdx || toIdx === fromIdx + 1) {
    return { valid: true, reason: null };
  }

  return {
    valid: false,
    reason: `Invalid status transition: ${fromStatus} -> ${toStatus}. Allowed transitions follow open -> in_progress -> resolved -> closed.`,
  };
}

function validatePriority(priority) {
  if (!VALID_PRIORITIES.has(priority)) {
    return {
      valid: false,
      reason: `Invalid priority "${priority}". Allowed: low, medium, high, critical.`,
    };
  }
  return { valid: true, reason: null };
}

function normalizeValue(value) {
  return value === undefined ? null : value;
}

module.exports = {
  VALID_PRIORITIES,
  VALID_STATUSES,
  STATUS_INDEX,
  EDITABLE_INCIDENT_FIELDS,
  FIELD_VERSION_MAP,
  validateStatusTransition,
  validatePriority,
  normalizeValue,
};
