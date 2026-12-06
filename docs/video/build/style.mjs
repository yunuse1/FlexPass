// Shared look (RMF-style): navy section cards, lower-left caption card, lower-right section pill.
import path from 'node:path'; import { root } from './lib.mjs';
const FONTS = path.join(root, 'public/fonts');
export const css = `
@font-face{font-family:BC;font-weight:700;src:url(file://${FONTS}/bc-700-latin.woff2) format("woff2")}
@font-face{font-family:BC;font-weight:600;src:url(file://${FONTS}/bc-600-latin.woff2) format("woff2")}
:root{--navy:#13254a;--blue:#2b4a85;--sand:#efe5d1;--bg:#f4f6fa;--text:#16203a;--gold:#e8a317;--muted:#5d6782}
*{box-sizing:border-box;margin:0}
html,body{width:1920px;height:1080px;overflow:hidden}
body{font-family:system-ui,-apple-system,"Segoe UI",Roboto,Arial,sans-serif;color:#f7f2e8;background:radial-gradient(1200px 800px at 20% 10%,#1d3566 0%,#13254a 55%,#0c1a38 100%);position:relative}
body:not(.go) *{animation-play-state:paused!important}
.h{font-family:BC,"Arial Narrow",sans-serif;font-weight:700;letter-spacing:.01em}
.abs{position:absolute;inset:0}
.fade{opacity:0;transform:translateY(18px);animation:in .7s ease-out forwards}
@keyframes in{to{opacity:1;transform:none}}
@keyframes cc{0%{opacity:0;transform:translateY(14px)}9%{opacity:1;transform:none}91%{opacity:1;transform:none}100%{opacity:0}}
.cap{position:absolute;left:44px;bottom:44px;width:720px;background:rgba(15,28,60,.94);border-left:9px solid #e8a317;border-radius:22px;padding:24px 34px 26px 32px;box-shadow:0 10px 36px rgba(0,0,0,.35)}
.cap .term{font-family:BC,"Arial Narrow",sans-serif;font-weight:700;font-size:54px;line-height:1.05;color:#fff}
.cap .d{font-size:29px;line-height:1.3;margin-top:8px;color:#d9e1f5}
.pill{position:absolute;right:34px;bottom:34px;background:rgba(15,28,60,.94);color:#e8a317;font-weight:700;letter-spacing:.14em;font-size:24px;padding:13px 26px;border-radius:999px;box-shadow:0 6px 20px rgba(0,0,0,.3)}
.logo{display:inline-flex;align-items:center;gap:24px}
.diamond{width:84px;height:84px;background:var(--gold);transform:rotate(45deg) scale(.7);border-radius:10px}
`;
export const esc = (term) => String(term).replace(/&/g, '&amp;').replace(/</g, '&lt;');
export const capHtml = (term, d, anim = '') => `<div class="cap" ${anim ? `style="${anim}"` : ''}><div class="term">${esc(term)}</div><div class="d">${esc(d)}</div></div>`;
export const pillHtml = (term, anim = '') => `<div class="pill" ${anim ? `style="${anim}"` : ''}>${esc(term)}</div>`;
export const page = (body, extra = '') => `<!doctype html><html><head><meta charset="utf-8"><style>${css}${extra}</style></head><body>${body}</body></html>`;
