import { guardPage } from '../auth.js';
import { setButtonBusy, escapeHtml, showMessage, renderTopMenu } from '../ui.js';
import { rpc } from '../class-helpers.js';
import { formatMoney } from '../membership-helpers.js';

const me = await guardPage({ admin: true });
const $ = (id) => document.getElementById(id);

if (me) init();

async function init() {
  await renderTopMenu(me);
  $('refresh').addEventListener('click', async () => {
    const undo = setButtonBusy($('refresh'), 'Refreshing…');
    await load();
    undo();
  });
  await load();
  $('loading').hidden = true;
  $('content').hidden = false;
}

async function load() {
  const { data, error } = await rpc('dashboard_stats');
  if (error || !data) {
    showMessage($('page-message'), error ?? 'Dashboard data could not be loaded.');
    return;
  }
  $('page-message').hidden = true;
  const boxes = [
    ['Active members', data.active_members],
    ['Frozen', data.frozen],
    ['Expiring in 7 days', data.expiring_7d],
    ['Revenue this month', formatMoney(data.revenue_this_month)],
    ['Check-ins today', data.checkins_today],
    ['Bookings today', data.bookings_today],
    ['On waitlist', data.waitlist_count],
  ];
  $('kpi-grid').innerHTML = boxes.map(([name, value]) =>
    `<div class="summary-box"><b>${escapeHtml(value ?? 0)}</b><small>${escapeHtml(name)}</small></div>`).join('');

  const breakdown = data.plan_breakdown ?? [];
  const en = Math.max(1, ...breakdown.map((x) => Number(x.count)));
  $('plan-breakdown').innerHTML = breakdown.length
    ? breakdown.map((x) => `
        <div class="bar-row">
          <span>${escapeHtml(x.plan)}</span>
          <div class="progress" role="img" aria-label="${escapeHtml(x.plan)}: ${Number(x.count)}"><span style="width:${Math.round((Number(x.count) / en) * 100)}%"></span></div>
          <span>${Number(x.count)}</span>
        </div>`).join('')
    : '<p class="muted">No active memberships yet.</p>';
}
