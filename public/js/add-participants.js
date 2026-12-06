import { setButtonBusy, hideMessage, showMessage } from './ui.js';
import { rpc, formatDateShort, formatDateLong } from './class-helpers.js';
import { getActiveMembers, memberPicker } from './member-picker.js';

export async function addMembersToClass(classId, members, booking_type, session_date = null) {
  let added = 0;
  const errors = [];
  for (const u of members) {
    const { error } = await rpc('add_member_to_class', { p_class_id: classId, p_member_id: u.id, p_booking_type: booking_type, p_session_date: session_date });
    if (error) errors.push(error);
    else added += 1;
  }
  return { added, errors };
}

let dialog;
let picker;

function createDialog() {
  dialog = document.createElement('dialog');
  dialog.className = 'dialog';
  dialog.setAttribute('aria-labelledby', 'ap-title');
  dialog.innerHTML = `
    <div class="dialog__title">
      <h2 id="ap-title">Add participants</h2>
      <button type="button" class="dialog__close" data-close aria-label="Close">×</button>
    </div>
    <div class="dialog__body">
      <p id="ap-class" class="muted"></p>
      <div id="ap-message" hidden></div>
      <div class="field" id="ap-type-field">
        <span class="label-title" style="display:block;font-weight:600;color:var(--navy);margin-bottom:6px">Booking type</span>
        <label class="approval-box"><input type="radio" name="ap-type" value="single" checked> <span id="ap-single-text">This date only</span></label>
        <label class="approval-box"><input type="radio" name="ap-type" value="weekly"> Every week</label>
      </div>
      <div class="field">
        <label>Select members</label>
        <div id="ap-picker"></div>
        <div class="hint">Type a name and select from the list. You can select multiple members.</div>
      </div>
      <p class="hint">Added members are booked without approval.</p>
      <button type="button" class="button button--full" id="ap-add">Add selected</button>
    </div>`;
  document.body.appendChild(dialog);
  dialog.querySelector('[data-close]').addEventListener('click', () => dialog.close());
}

// classInfo: { id, name, one_off (boolean) }
export async function openAddParticipantDialog({ classInfo, session_date = null, excludedIds = new Set(), after }) {
  if (!dialog) createDialog();
  const message = dialog.querySelector('#ap-message');
  hideMessage(message);

  dialog.querySelector('#ap-class').textContent =
    `${classInfo.name}${session_date ? ` · ${formatDateLong(session_date)}` : classInfo.one_off ? '' : ' · every week'}`;

  const typeField = dialog.querySelector('#ap-type-field');
  const singleRadio = dialog.querySelector('input[name="ap-type"][value="single"]');
  const weeklyRadio = dialog.querySelector('input[name="ap-type"][value="weekly"]');
  if (classInfo.one_off) {
    typeField.hidden = true;
    singleRadio.checked = true;
  } else if (!session_date) {
    typeField.hidden = true;
    weeklyRadio.checked = true;
  } else {
    typeField.hidden = false;
    singleRadio.checked = true;
    dialog.querySelector('#ap-single-text').textContent = `Only ${formatDateShort(session_date)}`;
  }

  const members = await getActiveMembers();
  picker = memberPicker(dialog.querySelector('#ap-picker'), members, { excluded: excludedIds });

  const addButton = dialog.querySelector('#ap-add');
  addButton.onclick = async () => {
    hideMessage(message);
    const selected = picker.selectedItems();
    if (selected.length === 0) return showMessage(message, 'Select at least one member.');
    const booking_type = dialog.querySelector('input[name="ap-type"]:checked').value;
    const undo = setButtonBusy(addButton, 'Adding…');
    const { added, errors } = await addMembersToClass(classInfo.id, selected, booking_type, booking_type === 'single' ? session_date : null);
    undo();
    if (errors.length) {
      showMessage(message, `${added ? `${added} members added. ` : ''}Could not add: ${errors.join(' ')}`);
      picker.clear();
      if (added && after) after();
      return;
    }
    dialog.close();
    if (after) after(`${added} members added to the class.`);
  };

  dialog.showModal();
  dialog.querySelector('#ap-picker input').focus();
}
