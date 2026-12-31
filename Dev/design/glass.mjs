// The window on the computer lets the wallpaper show through. How well its text can be read in the worst case: over a white and over a black wallpaper.
//   node Dev/design/glass.mjs
import { ratio, mix } from './contrast.mjs';
const G = {
  dark:  { rail: '#1a1d21', card: '#1e2125', ink: '#f1f3f5', soft: '#b9c0c8', ok: '#62cc92', bad: '#ff9c90', accent: '#8fd3e0' },
  light: { rail: '#f4f6f8', card: '#ffffff', ink: '#15181c', soft: '#4a525b', ok: '#136c43', bad: '#a8231b', accent: '#0b5c6b' }
};
for (const [name, g] of Object.entries(G)) for (const [surf, a] of [['rail', .84], ['card', .93]]) {
  const worst = k => Math.min(...['#ffffff', '#000000'].map(w => ratio(g[k], mix(g[surf], w, a))));
  console.log(name, surf, 'alpha', a, Object.keys(g).filter(k => k.length > 4 || ['ink', 'soft', 'ok', 'bad'].includes(k)).filter(k => !['rail', 'card'].includes(k)).map(k => k + ' ' + worst(k).toFixed(2)).join('  '));
}
