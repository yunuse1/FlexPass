//
//   const calendar = buildCalendar(root, { firstWeek, lastWeek, load, block, click });
import { today, addDays, weekStart, isoWeekday, formatDateShort } from './class-helpers.js';

const WEEKDAYS_SHORT = ['', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

const escapeHtml = (m) => String(m ?? '').replace(/[&<>"']/g, (c) => ({
  '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;',
}[c]));
const minute = (time) => { const [h, m] = String(time).split(':').map(Number); return h * 60 + m; };
const key = (o) => `${o.class_id}|${o.session_date}`;

function weekLabel(start) {
  const a = new Date(`${start}T00:00:00Z`);
  const b = new Date(`${addDays(start, 6)}T00:00:00Z`);
  return a.getUTCMonth() === b.getUTCMonth()
    ? `${a.getUTCDate()}–${b.getUTCDate()} ${MONTHS[b.getUTCMonth()]}`
    : `${a.getUTCDate()} ${MONTHS[a.getUTCMonth()].slice(0, 3)} – ${b.getUTCDate()} ${MONTHS[b.getUTCMonth()].slice(0, 3)}`;
}
function relativeWeek(start) {
  const diff = Math.round((new Date(start) - new Date(weekStart(today()))) / 864e5 / 7);
  if (diff === 0) return 'This week';
  if (diff === 1) return 'Next week';
  if (diff === -1) return 'Last week';
  return diff > 0 ? `${diff} weeks from now` : `${-diff} weeks ago`;
}

const MEMBER_DESCRIPTION = '<span><i></i>Open</span><span><i class="mine"></i>Booked</span><span><i class="pending"></i>Pending approval</span><span><i class="full"></i>Full</span>';

export function buildCalendar(root, { firstWeek = null, lastWeek = null, load, block, click, description = MEMBER_DESCRIPTION }) {
  const isNarrow = () => window.innerWidth < 640;
  let week = weekStart(today());
  let selectedDay = today();
  let view = isNarrow() ? 'weekday' : 'week'; // phones start in the day view: its blocks are wide enough for touch
  let sessions = [];
  const map = new Map();

  root.innerHTML = `
    <div class="calendar-top">
      <button type="button" class="arrow-button" data-term="previous" aria-label="Previous week">‹</button>
      <div class="calendar-title" aria-live="polite"><b data-term="label"></b><small data-term="relative"></small></div>
      <button type="button" class="arrow-button" data-term="next" aria-label="Next week">›</button>
    </div>
    <div class="calendar-tool">
      <div class="view-select" role="tablist" aria-label="View">
        <button type="button" role="tab" data-view="weekday">Day</button>
        <button type="button" role="tab" data-view="week">Week</button>
      </div>
      <button type="button" class="button button--secondary button--small" data-term="today">Today</button>
      <label class="date-go">📅 <span class="hidden">Go to date</span><input type="date" data-term="session_date"></label>
    </div>
    <div class="day-strip" data-term="strip" aria-label="Days"></div>
    <div data-term="grid"></div>
    <div class="calendar-description">${description}</div>`;
  const $ = (name) => root.querySelector(`[data-term="${name}"]`);
  if (firstWeek) $('session_date').min = firstWeek;
  if (lastWeek) $('session_date').max = addDays(lastWeek, 6);

  root.addEventListener('click', (event) => {
    const h = event.target.closest('[data-term], [data-view], [data-weekday], [data-session]');
    if (!h) return;
    if (h.dataset.session) return click(map.get(h.dataset.session));
    if (h.dataset.view) { view = h.dataset.view; return render(); }
    if (h.dataset.weekday) { selectedDay = h.dataset.weekday; view = 'weekday'; return render(); }
    if (h.dataset.term === 'previous') return goToWeek(addDays(week, -7));
    if (h.dataset.term === 'next') return goToWeek(addDays(week, 7));
    if (h.dataset.term === 'today') return redirect(today());
  });
  $('session_date').addEventListener('change', (event) => { if (event.target.value) redirect(event.target.value); });

  function limit(start) {
    if (firstWeek && start < weekStart(firstWeek)) return weekStart(firstWeek);
    if (lastWeek && start > weekStart(lastWeek)) return weekStart(lastWeek);
    return start;
  }

  async function goToWeek(start) {
    const newValue = limit(start);
    selectedDay = addDays(newValue, isoWeekday(selectedDay) - 1);
    week = newValue;
    await refresh();
  }

  async function redirect(session_date) {
    week = limit(weekStart(session_date));
    selectedDay = session_date < week ? week : session_date > addDays(week, 6) ? week : session_date;
    await refresh();
  }

  async function refresh() {
    $('grid').innerHTML = '<div class="loading"><span class="spinner" aria-hidden="true"></span> Loading…</div>';
    sessions = (await load(week, addDays(week, 6))) ?? [];
    map.clear();
    sessions.forEach((o) => map.set(key(o), o));
    render();
  }

  function render() {
    const b = today();
    $('label').textContent = weekLabel(week);
    $('relative').textContent = relativeWeek(week);
    $('session_date').value = selectedDay;
    $('previous').disabled = !!firstWeek && week <= weekStart(firstWeek);
    $('next').disabled = !!lastWeek && week >= weekStart(lastWeek);
    root.querySelectorAll('[data-view]').forEach((d) => d.setAttribute('aria-selected', String(d.dataset.view === view)));

    const days = Array.from({ length: 7 }, (_, i) => addDays(week, i));
    $('strip').innerHTML = days.map((g) => {
      const o = sessions.filter((x) => x.session_date === g);
      const dots = o.slice(0, 4).map((x) => `<i class="${block(x).className.includes('mine') ? 'mine' : ''}"></i>`).join('');
      return `<button type="button" class="day-chip ${g === b ? 'today' : ''}" data-weekday="${g}" aria-pressed="${view === 'weekday' && g === selectedDay}">
        <small>${WEEKDAYS_SHORT[isoWeekday(g)]}</small><b>${new Date(`${g}T00:00:00Z`).getUTCDate()}</b><span class="dots">${dots}</span></button>`;
    }).join('');

    const columns = view === 'weekday' ? [selectedDay] : days;
    const visible = sessions.filter((o) => columns.includes(o.session_date));
    let first = 24;
    let last = 0;
    sessions.forEach((o) => {
      first = Math.min(first, Math.floor(minute(o.start_time) / 60));
      last = Math.max(last, Math.ceil(minute(o.end_time) / 60));
    });
    if (!sessions.length) { first = 7; last = 21; }
    last = Math.min(24, Math.max(last, first + 3));
    const PX = view === 'weekday' ? 64 : (isNarrow() ? 44 : 54);
    const height = (last - first) * PX;

    const start = `<div class="calendar-grid__start" style="background:var(--white)"></div>` + columns.map((g) =>
      `<div class="calendar-grid__start ${g === b ? 'today' : ''}">${WEEKDAYS_SHORT[isoWeekday(g)]}<small>${view === 'weekday' ? escapeHtml(formatDateShort(g)) : new Date(`${g}T00:00:00Z`).getUTCDate()}</small></div>`).join('');
    const axis = `<div class="calendar-axis" style="height:${height}px">${
      Array.from({ length: last - first }, (_, i) => (i ? `<span style="top:${i * PX}px">${String(first + i).padStart(2, '0')}:00</span>` : '')).join('')}</div>`;

    const currentMinute = (() => { const s = new Date(Date.now() + 3 * 3600e3); return s.getUTCHours() * 60 + s.getUTCMinutes(); })();
    const columnHtml = columns.map((g) => {
      const list = visible.filter((o) => o.session_date === g).sort((x, y) => minute(x.start_time) - minute(y.start_time));
      const stripEnd = [];
      const strip = new Map();
      list.forEach((o) => {
        let k = stripEnd.findIndex((end_time) => end_time <= minute(o.start_time));
        if (k < 0) { k = stripEnd.length; stripEnd.push(0); }
        stripEnd[k] = minute(o.end_time);
        strip.set(key(o), k);
      });
      const L = Math.max(1, stripEnd.length);
      const blocks = list.map((o) => {
        const b2 = block(o);
        const top = ((minute(o.start_time) - first * 60) / 60) * PX;
        const height = Math.max(((minute(o.end_time) - minute(o.start_time)) / 60) * PX, 46);
        const g2 = 100 / L;
        return `<button type="button" class="block ${b2.className}" data-session="${key(o)}"
          style="top:${top}px;height:${height - 2}px;left:calc(${strip.get(key(o)) * g2}% + 2px);width:calc(${g2}% - 4px)"
          aria-label="${escapeHtml(`${o.class_name}, ${o.start_time.slice(0, 5)}`)}">
          <b>${b2.top}</b>${b2.name}<br>${b2.bottom ?? ''}${b2.mark ?? ''}</button>`;
      }).join('');
      const lines = Array.from({ length: last - first }, (_, k) => (k ? `<div class="time-line" style="top:${k * PX}px"></div>` : '')).join('');
      const now = g === b && currentMinute >= first * 60 && currentMinute <= last * 60
        ? `<div class="now-line" style="top:${((currentMinute - first * 60) / 60) * PX}px"></div>` : '';
      return `<div class="calendar-column ${g === b ? 'today' : ''}" style="height:${height}px">${lines}${now}${blocks}</div>`;
    }).join('');

    const empty = view === 'weekday' && visible.length === 0
      ? '<div class="empty-list">No classes today.</div>' : '';
    $('grid').innerHTML = sessions.length === 0
      ? '<div class="card empty-list">No classes this week.</div>'
      : `${empty}<div class="calendar-grid ${view === 'weekday' ? 'day-view' : ''}" style="--columns:${columns.length}">${start}${axis}${columnHtml}</div>`;
  }

  return { redirect, refresh, session: (k) => map.get(k) };
}
