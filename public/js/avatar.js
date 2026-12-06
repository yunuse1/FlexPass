//
import { supabase } from './supabase.js';

export const PHOTO_BUCKET = 'profile-photos';
const COLORS = ['#efe5d1', '#dbe6fb', '#d9f0e3', '#fbe3d6', '#eadcf7', '#f7e9bd', '#d4eef0', '#f6dbe4', '#e2f0cb', '#fde2c4'];
const CACHE_KEY = 'flexpass-photo-urls-v1';
const CACHE_TTL_MS = 50 * 60 * 1000;
const photoUrls = new Map();
let loading = null;
let observer = null;

function escapeHtml(body) {
  return String(body ?? '').replace(/[&<>"']/g, (c) => ({
    '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;',
  }[c]));
}

export function initials(name) {
  return String(name ?? '?')
    .split(' ')
    .filter(Boolean)
    .slice(0, 2)
    .map((k) => k[0].toLocaleUpperCase('en-GB'))
    .join('') || '?';
}

export function avatarColor(key) {
  let h = 0;
  for (const c of String(key)) h = (h * 31 + c.charCodeAt(0)) >>> 0;
  return COLORS[h % COLORS.length];
}

export function avatarHtml(id, name, size = 26) {
  const url = photoUrls.get(id);
  const photo = url ? `background-image:url('${escapeHtml(url)}');` : '';
  return `<span class="avatar ${url ? 'avatar--photo' : ''}" data-member="${escapeHtml(id)}" style="width:${size}px;height:${size}px;font-size:${Math.round(size * 0.4)}px;background-color:${avatarColor(id)};${photo}" title="${escapeHtml(name)}" aria-hidden="true">${escapeHtml(initials(name))}</span>`;
}

export function avatarStackHtml(people, en = 6, size = 22) {
  if (!people.length) return '';
  const extra = people.length - en;
  return `<span class="avatar-stack">${people.slice(0, en).map((k) => avatarHtml(k.member_id, k.full_name, size)).join('')}${
    extra > 0 ? `<span class="avatar" style="width:${size}px;height:${size}px;font-size:${Math.round(size * 0.38)}px">+${extra}</span>` : ''}</span>`;
}

export function personHtml(id, name, size = 32) {
  return `<span class="person">${avatarHtml(id, name, size)}<span>${escapeHtml(name)}</span></span>`;
}

function apply(el) {
  const url = photoUrls.get(el.dataset.member);
  if (!url) return;
  el.style.backgroundImage = `url('${url}')`;
  el.classList.add('avatar--photo');
}

function applyToAll(root = document) {
  root.querySelectorAll?.('.avatar[data-member]').forEach(apply);
}

function readCache() {
  try {
    const k = JSON.parse(sessionStorage.getItem(CACHE_KEY) ?? 'null');
    if (k && k.end_time > Date.now()) return k.map;
  } catch { /* Storage unavailable */ }
  return null;
}

function writeCache(map) {
  try {
    sessionStorage.setItem(CACHE_KEY, JSON.stringify({ end_time: Date.now() + CACHE_TTL_MS, map }));
  } catch { /* Storage unavailable */ }
}

export function clearPhotoCache() {
  try { sessionStorage.removeItem(CACHE_KEY); } catch { /* Storage unavailable */ }
  loading = null;
}

export function loadPhotos() {
  if (!loading) {
    loading = (async () => {
      let map = readCache();
      if (!map) {
        map = {};
        const { data: members } = await supabase.rpc('facility_members');
        const paths = (members ?? []).filter((u) => u.photo_path).map((u) => u.photo_path);
        if (paths.length) {
          const { data } = await supabase.storage.from(PHOTO_BUCKET).createSignedUrls(paths, 3600);
          const urlByPath = new Map((data ?? []).filter((x) => x.signedUrl).map((x) => [x.path, x.signedUrl]));
          (members ?? []).forEach((u) => {
            if (u.photo_path && urlByPath.has(u.photo_path)) map[u.id] = urlByPath.get(u.photo_path);
          });
        }
        writeCache(map);
      }
      photoUrls.clear();
      Object.entries(map).forEach(([id, url]) => photoUrls.set(id, url));
      applyToAll();
      if (!observer) {
        observer = new MutationObserver((changes) => {
          changes.forEach((d) => d.addedNodes.forEach((n) => {
            if (n.nodeType !== 1) return;
            if (n.matches?.('.avatar[data-member]')) apply(n);
            applyToAll(n);
          }));
        });
        observer.observe(document.body, { childList: true, subtree: true });
      }
    })().catch(() => { loading = null; });
  }
  return loading;
}

export function resizeImage(file, size = 320) {
  return new Promise((resolve, reject) => {
    const address = URL.createObjectURL(file);
    const img = new Image();
    img.onload = () => {
      const k = Math.min(img.naturalWidth, img.naturalHeight);
      const c = document.createElement('canvas');
      c.width = size;
      c.height = size;
      const ctx = c.getContext('2d');
      ctx.imageSmoothingQuality = 'high';
      ctx.drawImage(img, (img.naturalWidth - k) / 2, (img.naturalHeight - k) / 2, k, k, 0, 0, size, size);
      URL.revokeObjectURL(address);
      let quality = 0.85;
      const attempt = () => c.toBlob((blob) => {
        if (!blob) return reject(new Error('Photo could not be processed.'));
        if (blob.size > 80000 && quality > 0.4) {
          quality -= 0.1;
          return attempt();
        }
        resolve(blob);
      }, 'image/jpeg', quality);
      attempt();
    };
    img.onerror = () => {
      URL.revokeObjectURL(address);
      reject(new Error('Photo could not be read. Try a different photo.'));
    };
    img.src = address;
  });
}
