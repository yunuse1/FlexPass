import { setButtonBusy, escapeHtml, hideMessage, showPageNotice } from './ui.js';
import { rpc, formatTime, formatDateLong } from './class-helpers.js';
import { openAddParticipantDialog } from './add-participants.js';

const key = (o) => `${o.class_id}|${o.session_date}`;
const safeId = (k) => k.replace(/[^a-z0-9]/gi, '');
const started = (o) => new Date(o.starts_at).getTime() <= Date.now();

export function sessionCards({ filter = () => true, refresh }) {
  const sessions = new Map();

  async function get(start, end) {
    const { data, error } = await rpc('session_list', { p_start_date: start, p_end_date: end });
    if (error) {
      showPageNotice(error, 'error');
      return null;
    }
    const list = data.filter(filter);
    list.forEach((o) => sessions.set(key(o), o));
    return list;
  }

  function card(o, { showDate, showInstructor }) {
    const k = key(o);
    const passed = started(o);
    const full = o.occupancy >= o.capacity;
    return `
      <li class="list-item ${passed ? 'list-item--inactive' : ''}" data-session="${k}">
        <div class="list-item__top">
          <div>
            <div class="class-time">${showDate ? `${escapeHtml(formatDateLong(o.session_date))} · ` : ''}${formatTime(o.start_time)} – ${formatTime(o.end_time)}</div>
            <div class="list-item__name">${escapeHtml(o.class_name)}
              <span class="label">${o.one_off ? 'One-time' : 'Every week'}</span></div>
            ${showInstructor ? `<div class="list-item__sub">Instructor: ${escapeHtml(o.instructor_name)}</div>` : ''}
            <div class="occupancy ${full ? 'occupancy--full' : ''}">${o.occupancy}/${o.capacity} people${full ? ' · Full' : ''}</div>
          </div>
          <div class="labels">${passed ? '<span class="label label--inactive">Past</span>' : ''}</div>
        </div>
        <div class="button-group">
          <button type="button" class="button button--secondary button--small" data-action="show" aria-expanded="false">Show participants</button>
          ${passed ? '' : `<button type="button" class="button button--small" data-action="add" ${full ? 'disabled' : ''}>+ Add participant</button>`}
        </div>
        <div class="participants" id="k-${safeId(k)}" hidden></div>
      </li>`;
  }

  function renderList(ul, list, { expanded = false, showDate = false, showInstructor = false, empty = '' } = {}) {
    if (!list || list.length === 0) {
      ul.innerHTML = `<li class="empty-list">${empty}</li>`;
      return;
    }
    ul.innerHTML = list.map((o) => card(o, { showDate, showInstructor })).join('');
    if (expanded) list.forEach((o) => loadParticipants(key(o)));
  }

  async function loadParticipants(k) {
    const o = sessions.get(k);
    const panel = document.getElementById(`k-${safeId(k)}`);
    if (!o || !panel) return;
    const button = panel.closest('[data-session]').querySelector('[data-action="show"]');

    const { data, error } = await rpc('session_participants', { p_class_id: o.class_id, p_session_date: o.session_date });
    if (error) return showPageNotice(error, 'error');
    o.participants = data;
    const passed = started(o);

    const future = data.filter((x) => !x.cannot_attend);
    const absent = data.filter((x) => x.cannot_attend);
    panel.innerHTML = data.length === 0
      ? '<p class="note-row">No approved participants for this class.</p>'
      : `<ul class="participant-list">
          ${future.map((x) => `
            <li>
              <span>${escapeHtml(x.full_name)}
                <span class="muted">${x.booking_type === 'weekly' ? '· every week' : ''}</span>
                ${passed && x.attended ? '<span class="label label--success">Attended</span>' : ''}
                ${x.phone ? `<br><a href="tel:${escapeHtml(x.phone.replace(/[^\d+]/g, ''))}">${escapeHtml(x.phone)}</a>` : ''}
              </span>
              ${passed ? '' : `<button type="button" class="button button--secondary button--small" data-action="remove" data-booking="${x.booking_id}">Remove</button>`}
            </li>`).join('')}
          ${absent.map((x) => `
            <li class="muted"><span><s>${escapeHtml(x.full_name)}</s> · not attending this week</span></li>`).join('')}
        </ul>`;
    panel.hidden = false;
    button.textContent = 'Hide participants';
    button.setAttribute('aria-expanded', 'true');
  }

  async function click(event) {
    const button = event.target.closest('button[data-action]');
    const card = button?.closest('[data-session]');
    if (!card) return;
    const k = card.dataset.session;
    const o = sessions.get(k);
    if (!o) return;
    const pageMessage = document.getElementById('page-message');
    if (pageMessage) hideMessage(pageMessage);

    if (button.dataset.action === 'show') {
      const panel = document.getElementById(`k-${safeId(k)}`);
      if (!panel.hidden) {
        panel.hidden = true;
        button.textContent = 'Show participants';
        button.setAttribute('aria-expanded', 'false');
        return;
      }
      const undo = setButtonBusy(button, 'Loading…');
      await loadParticipants(k);
      undo();
      button.textContent = 'Hide participants';
      return;
    }

    if (button.dataset.action === 'add') {
      if (!o.participants) await loadParticipants(k);
      openAddParticipantDialog({
        classInfo: { id: o.class_id, name: o.class_name, one_off: o.one_off },
        session_date: o.session_date,
        excludedIds: new Set((o.participants ?? []).map((x) => x.member_id)),
        after: async (message) => {
          await refresh();
          await loadParticipants(k);
          if (message) showPageNotice(message);
        },
      });
      return;
    }

    if (button.dataset.action === 'remove') {
      const x = (o.participants ?? []).find((y) => y.booking_id === button.dataset.booking);
      if (!x) return;
      const question = x.booking_type === 'weekly'
        ? `${x.full_name} has a weekly booking. Removing them will affect all future weeks. Continue?`
        : `${x.full_name} ${formatDateLong(o.session_date)} class booking be removed?`;
      if (!confirm(question)) return;
      const undo = setButtonBusy(button, '…');
      const { error } = await rpc('cancel_booking', { p_booking_id: x.booking_id });
      undo();
      if (error) return showPageNotice(error, 'error');
      await refresh();
      await loadParticipants(k);
      showPageNotice(`${x.full_name} was removed from the class.`);
    }
  }

  return { get, renderList, click, clear: () => sessions.clear() };
}
