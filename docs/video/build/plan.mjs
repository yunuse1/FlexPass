// v3 (silent) storyboard: scene order, durations of card scenes, section cards. Captions of demo clips come from out/raw/*.caps.json.
export const SECTIONS = {
  1: { label: 'SECTION 1', title: '1 · Problem', scope: 'Why studios and campus clubs need a better tool', pill: 'PROBLEM', dur: 1.3 },
  2: { label: 'SECTION 2', title: '2 · Architecture', scope: 'How the pieces fit together', pill: 'ARCHITECTURE', dur: 1.3 },
  3: { label: 'SECTION 3', title: '3 · Member app', scope: 'Sign in, calendar, booking and My Membership', pill: 'MEMBER APP', dur: 1.3 },
  4: { label: 'SECTION 4', title: '4 · One app, many facilities', scope: 'Studio or campus club: one setting switches names and wording', pill: 'MANY FACILITIES', dur: 1.3 },
  5: { label: 'SECTION 5', title: '5 · Everyday features', scope: 'Waitlist, membership freeze and penalty points', pill: 'FEATURES', dur: 1.3 },
  6: { label: 'SECTION 6', title: '6 · Staff & admin', scope: 'Approvals, dashboard, plan assignment and QR check-in', pill: 'STAFF & ADMIN', dur: 1.3 },
  7: { label: 'SECTION 7', title: '7 · Mobile', scope: 'The same app on a phone, 390 px wide', pill: 'MOBILE · 390 PX', dur: 1.3 },
  8: { label: 'SECTION 8', title: '8 · Value', scope: 'Pricing and estimated benefit (report section 5.11)', pill: 'VALUE', dur: 1.3 },
};
// Card durations of the MAIN (A) cut; the 2-minute (B) cut replays the same card recordings faster (see assemble.mjs, DUR_B).
export const DUR = { open: 4.0, problem: 6.0, arch: 12.8, value: 7.5, close: 3.0 };
export const DUR_B = { open: 3.2, problem: 4.2, arch: 8.0, value: 5.2, close: 2.4, choose: 0.9 };
// kind: card (recorded HTML), demo (browser clip, full screen), mobile (phone frame)
export const ORDER = [
  { id: 'open', kind: 'card' },
  { id: 'sec1', kind: 'card' }, { id: 'problem', kind: 'card' },
  { id: 'sec2', kind: 'card' }, { id: 'arch', kind: 'card' },
  { id: 'sec3', kind: 'card' }, { id: 'v_member', kind: 'demo', choose: 3 },
  { id: 'sec4', kind: 'card' }, { id: 'v_facility', kind: 'demo', choose: 4 },
  { id: 'sec5', kind: 'card' }, { id: 'v_waitlist', kind: 'demo', choose: 5 }, { id: 'v_freeze', kind: 'demo', choose: 5 }, { id: 'v_penalty', kind: 'demo', choose: 5 },
  { id: 'sec6', kind: 'card' }, { id: 'v_approve', kind: 'demo', choose: 6 }, { id: 'v_admin', kind: 'demo', choose: 6 }, { id: 'v_checkin', kind: 'demo', choose: 6 },
  { id: 'sec7', kind: 'card' }, { id: 'v_mobile', kind: 'mobile', choose: 7 },
  { id: 'sec8', kind: 'card' }, { id: 'value', kind: 'card' },
  { id: 'close', kind: 'card' },
];
// Seconds of dead hold trimmed from the END of each recorded clip (clip time, before any speed-up). Used by both cuts.
export const TRIM = { v_member: 3, v_facility: 5, v_waitlist: 4.8, v_freeze: 2, v_penalty: 4, v_approve: 1.5, v_admin: 3, v_checkin: 2.6, v_mobile: 1.2 };
