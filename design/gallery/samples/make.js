// Draws the sample screens of the prototype: node make.js (needs Playwright and Chromium).
const {chromium} = require('playwright');
const base = c => `<!doctype html><html lang="hu"><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<style>*{box-sizing:border-box;margin:0}body{font:16px/1.45 system-ui,sans-serif;background:${c.bg};color:${c.ink}}
nav{display:flex;gap:28px;align-items:center;padding:18px 48px;border-bottom:1px solid #0001}nav b{font-size:21px;margin-right:auto}
.wrap{padding:36px 48px}h1{font-size:44px;line-height:1.08;letter-spacing:-.02em;margin-bottom:14px}p{opacity:.78}
.btn{display:inline-block;background:${c.ac};color:#fff;border-radius:8px;padding:14px 26px;font-weight:650;margin-top:22px}
.split{display:grid;grid-template-columns:1fr 1fr;gap:44px;align-items:center}
.cards{display:grid;grid-template-columns:repeat(4,1fr);gap:18px;margin-top:30px}.c{background:#fff;color:#222;border-radius:12px;overflow:hidden;box-shadow:0 1px 4px #0002}
.c div.t{padding:12px 14px}.c b{display:block}.art{height:150px}
.hero{height:380px;border-radius:18px;position:relative;overflow:hidden}
.hero i,.art i{position:absolute;border-radius:50%}
input,.in{display:block;width:100%;border:1px solid #0003;border-radius:8px;padding:13px;margin-top:6px;background:#fff;color:#777;font:inherit}
label{display:block;margin-top:14px;font-weight:600;font-size:14px}
table{width:100%;border-collapse:collapse;background:#fff;color:#222;border-radius:12px;overflow:hidden}td,th{padding:14px 16px;text-align:left;border-bottom:1px solid #eee}
.stat{background:#fff;color:#222;border-radius:12px;padding:18px}.stat b{font-size:32px;display:block}
.bars{display:flex;gap:10px;align-items:flex-end;height:250px;background:#fff;border-radius:12px;padding:20px;margin-top:18px}.bars i{flex:1;background:${c.ac};border-radius:5px 5px 0 0}
.cal{display:grid;grid-template-columns:repeat(7,1fr);gap:8px}.cal div{background:#fff;color:#222;border-radius:8px;height:72px;padding:8px;font-size:13px}
.cal .x{background:${c.ac};color:#fff}
@media(max-width:600px){nav{padding:14px 18px;gap:12px}nav span{display:none}.wrap{padding:22px 18px}h1{font-size:30px}.split{grid-template-columns:1fr;gap:20px}
.cards{grid-template-columns:1fr 1fr;gap:10px}.hero{height:230px}.art{height:110px}.cal{gap:4px}.cal div{height:48px;padding:4px}.btn{display:block;text-align:center}}
</style>`;
const nav = (n, ...l) => `<nav><b>${n}</b>${l.map(x => `<span>${x}</span>`).join('')}</nav>`;
const art = (a, b, s = '') => `<div class="art" style="position:relative;overflow:hidden;background:${a}"><i style="width:110px;height:110px;left:28%;top:22%;background:${b}"></i>${s}</div>`;
const hero = (a, b, d) => `<div class="hero" style="background:${a}"><i style="width:300px;height:300px;right:-40px;top:-70px;background:${b}"></i><i style="width:220px;height:220px;left:12%;bottom:-60px;background:${d}"></i><i style="width:90px;height:90px;left:44%;top:30%;background:#fff9"></i></div>`;
const goods = (list) => `<div class="cards">${list.map(([t, p, a, b]) => `<div class="c">${art(a, b)}<div class="t"><b>${t}</b>${p}</div></div>`).join('')}</div>`;
const coins = [['Ezüst tallér 1780','24 900 Ft','#1f3a5f','#d9dde3'],['Arany 100 korona','389 000 Ft','#5a3b12','#f2c14e'],['Bronz érem','6 400 Ft','#3b2a22','#c07a4a'],['Forint sor 1946','18 200 Ft','#23463a','#b8c4bd']];
const cream = {bg:'#f7f2e8', ink:'#2a2118', ac:'#9a5b13'};
const S = {
  // the same shop front, before and after
  'shop-old': [{bg:'#fff',ink:'#000',ac:'#888'}, `<div style="font-family:serif;padding:14px"><h2>Érmebolt webáruház!!!</h2><p>Főoldal | Termékek | Kapcsolat | ÁSZF</p><hr><br><p>Üdvözöljük oldalunkon. Itt különféle érméket talál. Kérjük böngésszen kínálatunkban, és keressen bennünket bizalommal telefonon vagy e-mailben.</p><br><div style="display:flex;flex-wrap:wrap;gap:8px">${coins.concat(coins).map(c => `<div style="border:2px solid #999;width:150px;padding:6px;background:#eee"><div style="height:80px;background:#bbb"></div><u style="color:#00c">${c[0]}</u><br>${c[1]}</div>`).join('')}</div></div>`],
  'shop-new': [cream, nav('Érmetár','Érmék','Érmek','Papírpénz','Kosár (0)') + `<div class="wrap"><div class="split"><div><h1>Régi pénzek, megbízható forrásból</h1><p>Minden darabot szakértő vizsgál meg. Két hétig visszaküldheti, ha nem tetszik.</p><span class="btn">Megnézem a kínálatot</span></div>${hero('#3a2a14','#c9922e','#6e4b1b')}</div>${goods(coins)}</div>`],
  'product': [cream, nav('Érmetár','Érmék','Érmek','Papírpénz','Kosár (1)') + `<div class="wrap"><div class="split">${hero('#1f3a5f','#d9dde3','#8fa3bd')}<div><p>Ezüstérmék</p><h1>Mária Terézia tallér, 1780</h1><p>Utánveret, 28 gramm ezüst, kiváló állapot.</p><h1 style="margin-top:20px">24 900 Ft</h1><span class="btn">Kosárba teszem</span><p style="margin-top:18px">Holnap feladjuk · 14 nap visszaküldés</p></div></div></div>`],
  'checkout': [{bg:'#f4f6f8',ink:'#17202a',ac:'#1d6b4f'}, nav('Érmetár','Pénztár') + `<div class="wrap" style="max-width:760px;margin:auto"><h1>Már majdnem kész</h1><p>2 termék · 31 300 Ft</p><label>Név<span class="in">Minta Márta</span></label><label>Szállítási cím<span class="in">6720 Szeged, Példa utca 4.</span></label><label>Fizetés<span class="in">Bankkártya</span></label><span class="btn" style="display:block;text-align:center">Megrendelem</span></div>`],
  'stats': [{bg:'#eef1f6',ink:'#141b2b',ac:'#3b5bdb'}, nav('Forgalom','Ma','Hét','Hónap') + `<div class="wrap"><div style="display:grid;grid-template-columns:repeat(3,1fr);gap:14px"><div class="stat">Látogató<b>4 812</b></div><div class="stat">Rendelés<b>137</b></div><div class="stat">Bevétel<b>1,9 M</b></div></div><div class="bars">${[30,42,38,55,49,70,64,81,58,90,76,97].map(h=>`<i style="height:${h}%"></i>`).join('')}</div></div>`],
  'mail': [{bg:'#dfe7e2',ink:'#10241a',ac:'#c2410c'}, `<div style="max-width:640px;margin:0 auto;background:#fff;min-height:100vh">${nav('Koronás Kert')}<div class="wrap">${hero('#14532d','#84cc16','#fbbf24')}<h1 style="margin-top:24px">Itt a tavaszi ültetés ideje</h1><p>Hagymás virágok és gyümölcsfák 20% kedvezménnyel vasárnapig.</p><span class="btn">Megnézem az ajánlatot</span></div></div>`],
  'booking': [{bg:'#f3f0fa',ink:'#221a3a',ac:'#6d46c9'}, nav('Fodrászat Liget','Árak','Időpont','Elérhetőség') + `<div class="wrap"><h1>Válasszon időpontot</h1><p style="margin-bottom:22px">Január · a lila napokon van szabad hely.</p><div class="cal">${Array.from({length:28},(_,i)=>`<div class="${[2,4,8,11,15,16,22,24].includes(i)?'x':''}">${i+1}</div>`).join('')}</div></div>`],
  'prices': [{bg:'#f6f7f4',ink:'#1b241d',ac:'#2f7d4a'}, nav('Fodrászat Liget','Árak','Időpont','Elérhetőség') + `<div class="wrap"><h1>Árlista</h1><p style="margin-bottom:22px">Érvényes 2027. január 1-től.</p><table><tr><th>Szolgáltatás</th><th>Idő</th><th>Ár</th></tr>${[['Női hajvágás','60 perc','9 500 Ft'],['Férfi hajvágás','30 perc','5 500 Ft'],['Gyerek hajvágás','30 perc','4 200 Ft'],['Festés','120 perc','18 000 Ft'],['Melír','150 perc','22 000 Ft'],['Alkalmi frizura','90 perc','14 000 Ft']].map(r=>`<tr>${r.map(x=>`<td>${x}</td>`).join('')}</tr>`).join('')}</table></div>`],
  'blog': [{bg:'#101c24',ink:'#eef6f8',ac:'#e85d75'}, nav('Műhelynapló','Cikkek','Rólunk') + `<div class="wrap">${hero('#0e7490','#f97316','#e85d75')}<h1 style="margin-top:26px">Hogyan tisztítsunk ezüstérmét?</h1><p>Röviden: óvatosan, és legtöbbször sehogy. Elmondjuk, miért.</p></div>`],
  'contact': [{bg:'#fff7f3',ink:'#2b1a14',ac:'#c2410c'}, nav('Koronás Kert','Növények','Kapcsolat') + `<div class="wrap"><div class="split"><div><h1>Írjon nekünk</h1><p>Egy munkanapon belül válaszolunk.</p><label>Név<span class="in">Az Ön neve</span></label><label>E-mail<span class="in">pelda@pelda.hu</span></label><label>Üzenet<span class="in" style="height:110px">Miben segíthetünk?</span></label><span class="btn">Elküldöm</span></div>${hero('#7c2d12','#fb923c','#fde68a')}</div></div>`],
};
(async () => {
  const browser = await chromium.launch();
  for (const [device, size, scale] of [['desk', {width: 1280, height: 800}, 1], ['phone', {width: 390, height: 844}, 1.5]]) {
    const page = await browser.newPage({viewport: size, deviceScaleFactor: scale});
    for (const [name, [colors, body]] of Object.entries(S)) {
      await page.setContent(base(colors) + body);
      await page.screenshot({path: `${__dirname}/${name}-${device}.jpg`, type: 'jpeg', quality: 68});
    }
    await page.close();
  }
  await browser.close();
})();
