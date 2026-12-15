// Master artwork for the NearSide app icon: a lighthouse whose beam falls on the sea, under the Nova star.
//
//   node assets/brand/app-icon/app-icon.mjs
//
// writes, next to this file:
//   icon-light.svg  the default icon (iOS default appearance, Android, README)
//   icon-dark.svg   iOS dark appearance; the tinted appearance is this one in grayscale
//   icon-blue.svg   brand-blue variant, for marketing use
//   icon-macos.svg  the light icon on Apple's macOS grid: an 824 rounded square inside a
//                   transparent 1024 canvas, with the standard drop shadow. macOS does not
//                   mask app icons, so the desktop icon ladder is rendered from this one.
// README.md beside this file lists how each shipped raster is produced.
import { writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const STAR = 'M86 52 Q86 80 114 80 Q86 80 86 108 Q86 80 58 80 Q86 80 86 52 Z';
const TOWER = 'M61 224 L75 96 C76 91 80 88 86 88 C92 88 96 91 97 96 L111 224 Z';
const TOWER_SHADE = '40,60 82.5,60 79.5,228 40,228';
const SEA = 'M-8 220 C70 196, 152 208, 264 238 L264 264 L-8 264 Z';
// From the lamp, angled down to the right; the part under the sea is hidden by it.
const BEAM = '86,74 256,201 240,290 86,86';
const GLINT = { cx: 202, cy: 222, rx: 38, ry: 5.5 };

const PALETTES = {
  light: {
    sky: ['#b2cdf9', '#e6eefc', '#fbe7cf'], skyVertical: true,
    sea: ['#7ea6f2', '#4f7fe3'],
    tower: ['#ffffff', '#c3d3f8'], towerStroke: '#8fabef', shade: ['#6f93ea', 0.62], towerShadow: 0.36,
    beam: ['#f08a00', 0.66, 0.22], star: '#f08a00', glow: ['#f39a1a', 0.72, 10], glint: ['#ffc46b', 0.7],
  },
  blue: {
    sky: ['#3c73f0', '#2f62de', '#1b43ae'], skyVertical: false,
    sea: ['#d9e6ff', '#9ab8f5'],
    tower: ['#ffffff', '#e6eeff'], towerStroke: null, shade: ['#a9c2f7', 0.6], towerShadow: 0.3,
    beam: ['#ffbe55', 0.8, 0.26], star: '#ffb84d', glow: ['#ffd280', 0.75, 8], glint: ['#ffd38a', 0.75],
  },
  dark: {
    sky: ['#121a2b', '#0f1216'], skyVertical: true,
    sea: ['#6b9cff', '#3b68d6'],
    tower: ['#eef3ff', '#c7d6fa'], towerStroke: null, shade: ['#8ea8e8', 0.55], towerShadow: 0,
    beam: ['#f2a93b', 0.74, 0.22], star: '#f2a93b', glow: ['#f2a93b', 0.72, 8], glint: ['#f6c77e', 0.6],
  },
};

function stops(colors) {
  const at = colors.length === 2 ? ['0%', '100%'] : ['0%', '58%', '100%'];
  return colors.map((color, i) => `<stop offset="${at[i]}" stop-color="${color}"/>`).join('');
}

// The artwork on a 256 grid, as SVG elements; `id` prefixes every id so copies can share a document.
function artwork(mode, id) {
  const p = PALETTES[mode];
  const skyDir = p.skyVertical ? 'x1="0" y1="0" x2="0" y2="1"' : 'x1="0" y1="0" x2="1" y2="1"';
  const stroke = p.towerStroke ? ` stroke="${p.towerStroke}" stroke-width="1.4" stroke-linejoin="round"` : '';
  return `<defs>
    <linearGradient id="${id}sky" ${skyDir}>${stops(p.sky)}</linearGradient>
    <linearGradient id="${id}sea" x1="0" y1="0" x2="1" y2="1">${stops(p.sea)}</linearGradient>
    <linearGradient id="${id}tower" x1="0" y1="0" x2="0" y2="1">${stops(p.tower)}</linearGradient>
    <linearGradient id="${id}beam" x1="0" y1="0.3" x2="0.9" y2="0.9"><stop offset="0%" stop-color="${p.beam[0]}" stop-opacity="${p.beam[1]}"/><stop offset="55%" stop-color="${p.beam[0]}" stop-opacity="${p.beam[2]}"/><stop offset="100%" stop-color="${p.beam[0]}" stop-opacity="0"/></linearGradient>
    <radialGradient id="${id}glint" cx="0.5" cy="0.5" r="0.5"><stop offset="0%" stop-color="${p.glint[0]}" stop-opacity="${p.glint[1]}"/><stop offset="100%" stop-color="${p.glint[0]}" stop-opacity="0"/></radialGradient>
    <filter id="${id}glow" x="-40%" y="-40%" width="180%" height="180%"><feDropShadow dx="0" dy="0" stdDeviation="${p.glow[2]}" flood-color="${p.glow[0]}" flood-opacity="${p.glow[1]}"/></filter>
    <filter id="${id}towerShadow" x="-40%" y="-10%" width="180%" height="130%"><feDropShadow dx="3" dy="3" stdDeviation="4" flood-color="#1b43ae" flood-opacity="${p.towerShadow}"/></filter>
    <clipPath id="${id}seaClip"><path d="${SEA}"/></clipPath>
    <clipPath id="${id}towerClip"><path d="${TOWER}"/></clipPath>
  </defs>
  <rect width="256" height="256" fill="url(#${id}sky)"/>
  <polygon points="${BEAM}" fill="url(#${id}beam)"/>
  <g filter="url(#${id}towerShadow)"><path d="${TOWER}" fill="url(#${id}tower)"${stroke}/></g>
  <polygon points="${TOWER_SHADE}" fill="${p.shade[0]}" opacity="${p.shade[1]}" clip-path="url(#${id}towerClip)"/>
  <path d="${SEA}" fill="url(#${id}sea)"/>
  <ellipse cx="${GLINT.cx}" cy="${GLINT.cy}" rx="${GLINT.rx}" ry="${GLINT.ry}" fill="url(#${id}glint)" clip-path="url(#${id}seaClip)"/>
  <path d="${STAR}" fill="${p.star}" filter="url(#${id}glow)"/>`;
}

export function iconSvg(mode) {
  return `<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 256 256">\n  ${artwork(mode, 'i')}\n</svg>\n`;
}

// Apple's macOS app icon grid: 1024 canvas, 824 body at 100, ~185 corner radius, soft shadow below.
export function macosSvg() {
  return `<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
  <defs>
    <clipPath id="body"><rect x="100" y="100" width="824" height="824" rx="185" ry="185"/></clipPath>
    <filter id="drop" x="-10%" y="-10%" width="120%" height="125%"><feDropShadow dx="0" dy="12" stdDeviation="12" flood-color="#000" flood-opacity="0.28"/></filter>
  </defs>
  <rect x="100" y="100" width="824" height="824" rx="185" ry="185" fill="#b2cdf9" filter="url(#drop)"/>
  <g clip-path="url(#body)">
    <svg x="100" y="100" width="824" height="824" viewBox="0 0 256 256">${artwork('light', 'm')}</svg>
  </g>
</svg>
`;
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const here = dirname(fileURLToPath(import.meta.url));
  for (const mode of ['light', 'dark', 'blue']) writeFileSync(join(here, `icon-${mode}.svg`), iconSvg(mode));
  writeFileSync(join(here, 'icon-macos.svg'), macosSvg());
}
