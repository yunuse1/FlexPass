import { supabase } from '../supabase.js';
import { guardPage, PAGES } from '../auth.js';
import { hideMessage, showPageNotice, renderTopMenu } from '../ui.js';
import { today, addDays, formatDateShort, formatDateLong } from '../class-helpers.js';
import { sessionCards } from '../session-cards.js';
import { dateRangePanel } from '../date-range.js';
import { onLiveRefresh } from '../notifications.js';

const me = await guardPage({ roles: ['instructor'] });
let range = null;

const cards = sessionCards({ filter: (o) => o.instructor_id === me?.id, refresh: () => load() });
const $ = (id) => document.getElementById(id);

if (me) init();

async function init() {
  renderTopMenu(me);
  dateRangePanel({
    defaultStart: today(),
    defaultEnd: addDays(today(), 13),
    selected: (a) => { range = a; load(); },
    reset: () => { range = null; load(); },
  });
  $('content').addEventListener('click', cards.click);

  await load();
  showPending();
  onLiveRefresh(() => { load(); showPending(); });
  $('loading').hidden = true;
  $('content').hidden = false;
}

async function showPending() {
  const { count } = await supabase
    .from('bookings')
    .select('id, class_info:classes!inner (instructor_id)', { count: 'exact', head: true })
    .eq('status', 'pending')
    .eq('classInfo.instructor_id', me.id);
  const info = $('pending-info');
  if (count) {
    info.innerHTML = `You have <strong>${count}</strong> pending ${count === 1 ? 'request' : 'requests'} for your classes. <a href="${PAGES.approvals}">Go to Approvals →</a>`;
  }
  info.hidden = !count;
}

async function load() {
  hideMessage($('page-message'));
  cards.clear();
  const b = today();
  $('default-view').hidden = !!range;
  $('range-view').hidden = !range;

  if (range) {
    const list = await cards.get(range.start, range.end);
    if (!list) return;
    $('range-title').textContent = `${formatDateShort(range.start)} – ${formatDateShort(range.end)}`;
    cards.renderList($('range-list'), list, { showDate: true, empty: 'You have no classes on these dates.' });
    return;
  }

  const list = await cards.get(b, addDays(b, 15));
  if (!list) return;
  const tomorrow = addDays(b, 1);
  const now = Date.now();
  const todayItems = list.filter((o) => o.session_date === b && new Date(o.starts_at).getTime() > now - 2 * 3600e3);
  const tomorrowItems = list.filter((o) => o.session_date === tomorrow);
  const nextItems = list.filter((o) => o.session_date > tomorrow);

  $('today-section').hidden = todayItems.length === 0;
  cards.renderList($('today-list'), todayItems, { expanded: true });
  $('tomorrow-title').textContent = `Tomorrow · ${formatDateLong(tomorrow)}`;
  cards.renderList($('tomorrow-list'), tomorrowItems, { expanded: true, empty: 'You have no classes tomorrow.' });
  $('next-summary').textContent = `Next two weeks (${nextItems.length} classes)`;
  cards.renderList($('next-list'), nextItems, { showDate: true, empty: 'You have no classes in the next two weeks.' });
}
