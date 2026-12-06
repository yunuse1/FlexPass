import { supabase } from './supabase.js';

export const BRAND = Object.freeze({
  name: 'FlexPass',
  tagline: 'Membership & session pass',
  logo: '◆',
  primaryColor: '#13254a',
});
export const MARK_SVG = `<svg viewBox="0 0 32 32" aria-hidden="true"><path fill="currentColor" d="M16 2 30 16 16 30 2 16z"/></svg>`;

export const TERMS = Object.freeze({
  studio: Object.freeze({ session: 'Class', sessions: 'Classes', instructor: 'Instructor', facility: 'Studio' }),
  campus_club: Object.freeze({ session: 'Session', sessions: 'Sessions', instructor: 'Coach', facility: 'Club' }),
});

export const getTerms = (type) => TERMS[type] ?? TERMS.studio;

let facility = { name: BRAND.name, type: 'studio' };
export const getFacility = () => facility;
let termsObserver = null;
function applyTerms(root = document.body) {
  if (facility.type !== 'campus_club' || !root) return;
  const substitutions = [
    [/\bClasses\b/g, 'Sessions'],
    [/\bClass\b/g, 'Session'],
    [/\bInstructors\b/g, 'Coaches'],
    [/\bInstructor\b/g, 'Coach'],
  ];
  const replace = (value) => substitutions.reduce((text, [pattern, word]) => text.replace(pattern, word), value);
  const visit = (element) => {
    if (element.nodeType === Node.TEXT_NODE) {
      if (element.parentElement?.closest('script, style, option, textarea')) return;
      const next = replace(element.textContent);
      if (next !== element.textContent) element.textContent = next;
      return;
    }
    if (element.nodeType !== Node.ELEMENT_NODE || element.matches('script, style, option, textarea')) return;
    for (const attribute of ['aria-label', 'title', 'placeholder']) {
      if (element.hasAttribute(attribute)) element.setAttribute(attribute, replace(element.getAttribute(attribute)));
    }
    element.childNodes.forEach(visit);
  };
  visit(root);
}
export async function loadFacility() {
  const { data } = await supabase.from('settings').select('facility_name, facility_type').maybeSingle();
  const previousName = facility.name;
  facility = {
    name: data?.facility_name?.trim() || BRAND.name,
    type: data?.facility_type in TERMS ? data.facility_type : 'studio',
  };
  document.title = document.title.replace(previousName, facility.name);
  document.querySelectorAll('.facility-name').forEach((element) => { element.textContent = facility.name; });
  document.documentElement.style.setProperty('--navy', BRAND.primaryColor);
  document.querySelectorAll('meta[name="theme-color"]').forEach((meta) => { meta.content = BRAND.primaryColor; });
  document.querySelectorAll('meta[name="apple-mobile-web-app-title"]').forEach((meta) => { meta.content = facility.name; });
  applyTerms();
  if (!termsObserver && document.body) {
    termsObserver = new MutationObserver((mutations) => mutations.forEach(({ addedNodes }) => addedNodes.forEach(applyTerms)));
    termsObserver.observe(document.body, { childList: true, subtree: true });
  }
  return facility;
}
