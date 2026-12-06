import { guardPage } from '../auth.js';
import { escapeHtml, showPageNotice, renderTopMenu } from '../ui.js';
import { rpc } from '../class-helpers.js';
import { getFacility, getTerms } from '../brand.js';
import { onLiveRefresh } from '../notifications.js';
import { statusBadge, daysLeft, formatMoney, formatDateYear, PLAN_KIND_LABELS, PAYMENT_METHOD_LABELS, formatTimestamp } from '../membership-helpers.js';

const me = await guardPage({ roles: ['member'] });
const $ = (id) => document.getElementById(id);

if (me) init();

async function init() {
  await renderTopMenu(me);
  await load();
  onLiveRefresh(load);
  $('loading').hidden = true;
  $('content').hidden = false;
}

async function load() {
  const { data, error } = await rpc('my_membership');
  if (error) {
    showPageNotice(error, 'error');
    return;
  }
  if (!data || !data.membership) {
    $('empty-state').hidden = false;
    $('membership-card').hidden = true;
    $('payment-card').hidden = true;
    return;
  }
  render(data);
}

function render({ membership: m, plan, reserved_upcoming: reserved, recent_payments: payments }) {
  const terms = getTerms(getFacility().type);
  $('empty-state').hidden = true;
  $('membership-card').hidden = false;

  $('plan-name').textContent = plan.name;
  $('plan-type').textContent = `${PLAN_KIND_LABELS[plan.kind] ?? plan.kind} plan`;
  $('status-badge').innerHTML = statusBadge(m.status);
  $('start_time').textContent = formatDateYear(m.start_date);
  $('end_time').textContent = formatDateYear(m.end_date);
  const weekday = daysLeft(m.end_date);
  $('remaining-day').textContent = m.status === 'active' || m.status === 'frozen' ? String(Math.max(weekday, 0)) : '–';
  $('reserved').textContent = `${reserved ?? 0} ${(reserved ?? 0) === 1 ? terms.session.toLowerCase() : terms.sessions.toLowerCase()}`;

  const creditSection = $('credit-section');
  creditSection.hidden = false;
  if (plan.kind === 'unlimited' || m.credits_left == null) {
    $('credit-label').textContent = `${terms.sessions} included`;
    $('credit-count').textContent = 'Unlimited';
    $('credit-bar').hidden = true;
    $('credit-note').textContent = '';
  } else {
    $('credit-bar').hidden = false;
    const total = Math.max(plan.credits ?? m.credits_left, 1);
    const remaining = m.credits_left;
    const percent = Math.min(100, Math.round((remaining / total) * 100));
    $('credit-label').textContent = `${terms.sessions} remaining`;
    $('credit-count').textContent = `${remaining} / ${total}`;
    $('credit-bar').setAttribute('aria-valuemax', String(total));
    $('credit-bar').setAttribute('aria-valuenow', String(remaining));
    $('credit-bar').classList.toggle('progress--warning', remaining <= 1);
    $('credit-fill').style.width = `${percent}%`;
    const empty = Math.max(remaining - (reserved ?? 0), 0);
    $('credit-note').textContent =
      `${empty} credit${empty === 1 ? '' : 's'} available to book after your upcoming bookings.`;
  }

  const freeze = $('freeze-note');
  freeze.hidden = !m.frozen_from;
  if (m.frozen_from) {
    freeze.textContent = `Freeze ${m.status === 'frozen' ? 'in effect' : 'scheduled'}: ${formatDateYear(m.frozen_from)} – ${formatDateYear(m.frozen_until)}. Your end date already includes the freeze.`;
  }
  $('ended-note').hidden = m.status === 'active' || m.status === 'frozen';

  const card = $('payment-card');
  card.hidden = false;
  $('payments').innerHTML = payments?.length
    ? `<table class="table">
        <thead><tr><th>Date</th><th>Method</th><th>Note</th><th class="count">Amount</th></tr></thead>
        <tbody>${payments.map((o) => `
          <tr><td>${escapeHtml(formatTimestamp(o.paid_at))}</td><td>${escapeHtml(PAYMENT_METHOD_LABELS[o.method] ?? o.method)}</td>
          <td>${escapeHtml(o.note ?? '')}</td><td class="count">${escapeHtml(formatMoney(o.amount))}</td></tr>`).join('')}
        </tbody></table>`
    : '<p class="muted">No payments recorded yet.</p>';
}
