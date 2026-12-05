import { today } from './class-helpers.js';

const PARA = new Intl.NumberFormat('en-US', { style: 'currency', currency: 'TRY' });
export const formatMoney = (n) => PARA.format(Number(n) || 0);

const DATE = new Intl.DateTimeFormat('en-GB', { timeZone: 'UTC', day: 'numeric', month: 'short', year: 'numeric' });
export const formatDateYear = (term) => (term ? DATE.format(new Date(`${String(term).slice(0, 10)}T00:00:00Z`)) : '–');
const TIMESTAMP_FORMAT = new Intl.DateTimeFormat('en-GB', {
  timeZone: 'Europe/Istanbul', day: 'numeric', month: 'short', year: 'numeric',
});
export const formatTimestamp = (value) => (value ? TIMESTAMP_FORMAT.format(new Date(value)) : '–');

export const PLAN_KIND_LABELS = { unlimited: 'Unlimited', pack: 'Pack', drop_in: 'Drop-in' };
export const PAYMENT_METHOD_LABELS = { cash: 'Cash', card: 'Card', transfer: 'Bank transfer' };
const STATUS_LABELS = {
  active: ['Active', 'label--success'],
  frozen: ['Frozen', ''],
  expired: ['Expired', 'label--inactive'],
  cancelled: ['Cancelled', 'label--error'],
};
export function statusBadge(status) {
  const [name, className] = STATUS_LABELS[status] ?? [status, ''];
  return `<span class="label ${className}">${name}</span>`;
}

export function daysLeft(end_time) {
  const diff = new Date(`${end_time}T00:00:00Z`) - new Date(`${today()}T00:00:00Z`);
  return Math.round(diff / 86400000);
}

export function planLabel(plan) {
  const detail = plan.kind === 'unlimited' ? 'unlimited' : `${plan.credits} credit${plan.credits === 1 ? '' : 's'}`;
  return `${plan.name} (${detail})`;
}
