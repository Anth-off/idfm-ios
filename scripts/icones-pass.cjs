// Génère les icônes opaques et leurs aperçus à partir des mêmes tracés vectoriels.
// Outil de dessin hors compilation. Utiliser Node avec sharp 0.34 et @resvg/resvg-js 2.6.
const fs = require('node:fs/promises');
const path = require('node:path');
const { Resvg } = require('@resvg/resvg-js');
const sharp = require('sharp');

const colors = {
  Blue: ['9CDAFF', '3479FF', '102691', '071554'],
  Mint: ['A3FFDF', '04CFA3', '006978', '00304B'],
  Purple: ['E8BDFF', '9D54FF', '4E1399', '210A52'],
  Coral: ['FFD5AD', 'FF6353', 'BB164B', '610E38'],
  Sun: ['FFF5AA', 'FFBD23', 'ED6103', '682900'],
  Pink: ['FFDAFC', 'FF72CE', 'BA178E', '520958'],
};

function artwork(motif, palette) {
  const [light, main, dark, ink] = palette.map(c => '#' + c);
  const defs = `<defs>
    <linearGradient id="sky" x2=".35" y2="1"><stop stop-color="${light}"/><stop offset=".44" stop-color="${main}"/><stop offset="1" stop-color="${dark}"/></linearGradient>
    <linearGradient id="paper" x2=".3" y2="1"><stop stop-color="#fff"/><stop offset=".64" stop-color="#fff"/><stop offset="1" stop-color="${light}"/></linearGradient>
    <linearGradient id="glass" x2=".5" y2=".97"><stop stop-color="${dark}"/><stop offset="1" stop-color="${ink}"/></linearGradient>
    <radialGradient id="face" cx=".35" cy=".2" r=".82"><stop stop-color="${light}"/><stop offset=".55" stop-color="${main}"/><stop offset="1" stop-color="${dark}"/></radialGradient>
    <linearGradient id="ground" x2=".2" y2=".95"><stop stop-color="${dark}"/><stop offset="1" stop-color="${ink}"/></linearGradient>
  </defs>`;
  const line = (d, stroke, width) => `<path d="${d}" stroke="${stroke}" stroke-width="${width}" stroke-linecap="round" stroke-linejoin="round" fill="none"/>`;
  const circle = (cx, cy, r, fill) => `<circle cx="${cx}" cy="${cy}" r="${r}" fill="${fill}"/>`;
  const base = `<rect width="256" height="256" fill="url(#sky)"/>
    <path d="M-9 189L72 111V-7M98 265V178L196 80H263M-15 28L98 142H270M-6 114H267" stroke="#fff" opacity=".14" fill="none" stroke-width="5"/>
    <path d="M-14 239L47 178H148L267 59" stroke="#fff" opacity=".23" fill="none" stroke-width="11"/>`;
  let surface;
  if (motif === 'Mascot') {
    surface = `<rect width="256" height="256" fill="url(#ground)"/>
      <path d="M-5 80L55 135H114L267 22M40 266L125 145H264M-4 44H260M55 -12L149 265" stroke="${light}" opacity=".13" fill="none" stroke-width="5"/>
      ${line('M-8 209L95 122H167L264 44', main, 13)}
      ${circle(128,133,88,ink)}${circle(128,128,88,'#fff')}${circle(128,128,80,'url(#face)')}
      <g transform="rotate(-6 128 128)">
      ${[99,157].map(x => `<ellipse cx="${x}" cy="120" rx="19" ry="25" fill="#fff"/>${circle(x+3,122,12,ink)}${circle(x+7,117,4,'#fff')}`).join('')}
      ${line('M110 160Q128 181 146 160',ink,8)}
      <g fill="#fff" opacity=".4"><ellipse cx="80" cy="152" rx="10" ry="5"/><ellipse cx="176" cy="152" rx="10" ry="5"/></g></g>
      <path d="M205 22Q205 45 183 48Q205 51 205 74Q208 51 229 48Q208 45 205 22" fill="#fff"/>`;
  } else if (motif === 'Ticket') {
    const ticket = 'M57 69H199Q214 69 214 85V113A15 15 0 0 0 214 143V171Q214 187 199 187H57Q42 187 42 171V143A15 15 0 0 0 42 113V85Q42 69 57 69Z';
    surface = base + `<g transform="rotate(-23 128 128)">
      <path d="${ticket}" fill="${ink}" transform="translate(-3 10)" opacity=".55"/>
      <path d="${ticket}" fill="url(#paper)"/>${line('M76 147L98 125H119L142 102',dark,10)}
      ${[ [76,147],[108,125],[142,102] ].map(([x,y])=>circle(x,y,10,ink)+circle(x,y,4,'#fff')).join('')}
      <path d="M163 73V184" stroke="${main}" stroke-width="4" stroke-dasharray="7 6"/>
      ${[0,6,12,21,26,34,41,46,54,60,67,73].map((y,i)=>line('M177 '+(91+y)+'H193',ink,i%3+1)).join('')}</g>`;
  } else if (motif === 'Metro') {
    surface = base + circle(128,138,88,ink) + circle(128,127,88,'url(#paper)') + circle(128,127,75,'url(#glass)')
      + line('M88 162V92L128 139L168 92V162','#fff',19);
  } else {
    const bus = motif === 'Bus';
    surface = base + (bus
      ? `<g fill="${ink}"><rect x="69" y="169" width="25" height="49" rx="9"/><rect x="162" y="169" width="25" height="49" rx="9"/>
         <rect x="39" y="90" width="21" height="39" rx="8"/><rect x="196" y="90" width="21" height="39" rx="8"/></g>`
      : line('M99 171L64 222M157 171L192 222M86 203H170',ink,10)+line('M122 49L102 34H154L137 49',ink,7));
    const front = bus
      ? 'M56 78Q56 44 87 44H169Q200 44 200 78V174Q200 195 179 195H77Q56 195 56 174Z'
      : 'M62 88Q67 44 108 44H148Q189 44 194 88L200 156Q200 188 164 192H92Q56 188 56 156Z';
    surface += `<path d="${front}" transform="translate(0 6)" opacity=".85" fill="${ink}"/><path d="${front}" fill="url(#paper)"/>
      ${line('M105 64H151',dark,10)}
      <rect x="71" y="79" width="114" height="62" rx="${bus?10:21}" fill="url(#glass)"/>
      <path d="M83 129L116 91H142L109 129Z" fill="#fff" opacity=".16"/>
      ${bus?line('M128 81V138','#fff',5):''}
      ${line('M117 162H139',main,6)}
      ${[86,170].map(x=>circle(x,162,10,ink)+circle(x,162,5,'#fff')).join('')}`;
  }
  return `<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 256 256">${defs}${surface}</svg>`;
}

async function generate() {
  const root = path.join(__dirname, '../Ligne/Assets.xcassets');
  for (const motif of ['Mascot', 'Train', 'Ticket', 'Bus', 'Metro']) {
    for (const [key, palette] of Object.entries(colors)) {
      const name = 'Pass' + motif + key;
      const source = new Resvg(artwork(motif, palette)).render().asPng();
      for (const icon of [true, false]) {
        const folder = path.join(root, name + (icon ? '.appiconset' : 'Preview.imageset'));
        await fs.mkdir(folder, { recursive: true });
        const filename = name + '.png';
        const images = icon ? [{ filename, idiom: 'universal', platform: 'ios', size: '1024x1024' }]
          : [{ filename, idiom: 'universal', scale: '3x' }];
        await fs.writeFile(path.join(folder, 'Contents.json'), JSON.stringify({ images, info: { author: 'xcode', version: 1 } }, null, 2) + '\n');
        await sharp(source).resize(icon ? 1024 : 180).removeAlpha().png({ compressionLevel: 9 }).toFile(path.join(folder, filename));
      }
    }
  }
}

generate().catch(error => { console.error(error.message); process.exitCode = 1; });
