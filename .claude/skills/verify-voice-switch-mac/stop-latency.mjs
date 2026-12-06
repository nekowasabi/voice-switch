// Reads one --simulate log; prints ms from stop-word speech end to the HUD stop glyph and to the stop-word finish.
import fs from 'fs';
const [log, endMs] = [process.argv[2], Number(process.argv[3])];
const lines = fs.readFileSync(log, 'utf8').split('\n');
const at = re => { const l = lines.find(x => re.test(x)); return l ? Date.parse(l.slice(0, 24)) : null; };
const start = at(/simulate: feed start/);
const hud = at(/hud: .*phase=(stopping|ended)/);
const fin = at(/dictation finished by stop word/);
const leaked = lines.some(l => /dictation ended by/.test(l));
const d = t => (t == null || start == null ? 'none' : t - start - endMs);
console.log(`hudMs=${d(hud)} finishMs=${d(fin)} endedOtherwise=${leaked} log=${log}`);
