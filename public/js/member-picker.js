import { supabase } from './supabase.js';
import { escapeHtml } from './ui.js';

let memberCache = null;

export async function getActiveMembers(refresh = false) {
  if (memberCache && !refresh) return memberCache;
  const { data } = await supabase
    .from('profiles')
    .select('id, full_name, username')
    .eq('role', 'member')
    .eq('active', true)
    .order('full_name');
  memberCache = data ?? [];
  return memberCache;
}

const small = (s) => String(s ?? '').toLocaleLowerCase('en-GB');

export function memberPicker(container, members, options = {}) {
  let excluded = options.excluded ?? new Set();
  const selected = new Map();
  const identity = `us-${Math.random().toString(36).slice(2, 8)}`;

  container.className = 'member-picker';
  container.innerHTML = `
    <input type="search" id="${identity}" placeholder="Type a member name…" autocomplete="off"
           aria-label="Search members" aria-controls="${identity}-list">
    <ul class="suggestion-list" id="${identity}-list" hidden></ul>
    <div class="chips" aria-live="polite"></div>`;
  const input = container.querySelector('input');
  const list = container.querySelector('.suggestion-list');
  const chips = container.querySelector('.chips');

  function renderSuggestion() {
    const searched = small(input.value.trim());
    if (!searched) {
      list.hidden = true;
      return;
    }
    const matching = members
      .filter((u) => !excluded.has(u.id) && !selected.has(u.id))
      .filter((u) => small(u.full_name).includes(searched) || small(u.username).includes(searched))
      .slice(0, 8);
    list.innerHTML = matching.length
      ? matching.map((u) => `<li><button type="button" data-id="${u.id}">${escapeHtml(u.full_name)} <span class="muted">@${escapeHtml(u.username)}</span></button></li>`).join('')
      : '<li class="empty">No matching members.</li>';
    list.hidden = false;
  }

  function renderChips() {
    chips.innerHTML = [...selected.values()].map((u) => `
      <span class="chip">${escapeHtml(u.full_name)}
        <button type="button" data-remove="${u.id}" aria-label="${escapeHtml(u.full_name)} remove selection">×</button>
      </span>`).join('');
  }

  input.addEventListener('input', renderSuggestion);
  input.addEventListener('keydown', (event) => {
    if (event.key === 'Enter') {
      event.preventDefault();
      list.querySelector('button[data-id]')?.click();
    }
  });
  list.addEventListener('click', (event) => {
    const b = event.target.closest('button[data-id]');
    if (!b) return;
    const u = members.find((x) => x.id === b.dataset.id);
    if (u) selected.set(u.id, u);
    input.value = '';
    list.hidden = true;
    renderChips();
    input.focus();
  });
  chips.addEventListener('click', (event) => {
    const b = event.target.closest('button[data-remove]');
    if (!b) return;
    selected.delete(b.dataset.remove);
    renderChips();
  });

  return {
    selectedItems: () => [...selected.values()],
    clear: () => {
      selected.clear();
      input.value = '';
      list.hidden = true;
      renderChips();
    },
    setExclusions: (newValue) => {
      excluded = newValue;
    },
  };
}
