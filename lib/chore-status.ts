export type ChoreStatus = "overdue" | "due-today" | "upcoming";

// Shared by the chore card and the dashboard's "due soon" preview so the
// date math (and what counts as "today") only lives in one place.
export function getChoreStatus(dueDateIso: string): ChoreStatus {
  const today = new Date();
  today.setHours(0, 0, 0, 0);
  const due = new Date(dueDateIso);
  due.setHours(0, 0, 0, 0);

  if (due < today) return "overdue";
  if (due.getTime() === today.getTime()) return "due-today";
  return "upcoming";
}

// A turn can be marked done from this many days before it's due. The database
// enforces the same number in complete_assignment (migration 0011).
const OPENS_DAYS_BEFORE = 2;

// ponytail: uses the viewer's local date, the database uses UTC; they can
// disagree for a few hours around midnight (the DB's answer wins).
export function isDoable(dueDateIso: string): boolean {
  const opens = new Date(dueDateIso);
  opens.setDate(opens.getDate() - OPENS_DAYS_BEFORE);
  opens.setHours(0, 0, 0, 0);
  return opens.getTime() <= Date.now();
}
