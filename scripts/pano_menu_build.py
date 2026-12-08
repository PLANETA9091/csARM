#!/usr/bin/env python3
"""csARM: build the REAL CS:GO Panorama main menu as a static web page.

Sources (TrevenT/CSGOPanorama code.pbin dumps):
  <pano_src>/styles/mainmenu.css, csgostyles.css  — original Panorama CSS
  <images_dir>/icons/ui/*.svg, ...                — original art (from u1 shard)
Output: <out>/index.html + menu.css + icons/  (Android WebView menu)

Panorama CSS -> web CSS translation covers the properties actually used in
mainmenu.css / csgostyles.css: flow-children, horizontal-align, vertical-align,
fit-children, gradient(...), brightness/blur, split transition-* props,
visibility, position: absolute(x, y), @keyframes 'name'.
Unknown properties are dropped (never fatal).
"""
import os, re, shutil, sys

# ---------------------------------------------------------------- css bridge
def find_blocks(text):
    """Split text into (header, body) top-level blocks { ... } handling nesting."""
    blocks = []
    i, n = 0, len(text)
    while i < n:
        open_i = text.find('{', i)
        if open_i < 0:
            break
        header = text[i:open_i].strip()
        depth = 1
        j = open_i + 1
        while j < n and depth:
            c = text[j]
            if c == '{':
                depth += 1
            elif c == '}':
                depth -= 1
            j += 1
        blocks.append((header, text[open_i + 1:j - 1]))
        i = j
    return blocks

PANO_DROP = ('tooltip-position', 'tooltip-body-position', 'sound-trans', 'sound-dest',
             'sound-transition', 'sound-transitionon', 'dirtiable', 'hittest',
             'tab-position', 'clipboard-text', 'ui-scale', 'precache', 'text-wrap',
             'max-width-shrink-percentage', 'wash-color', 'imgsrc')

def parse_props(body):
    props = []
    for raw in re.split(r';', body):
        raw = raw.strip()
        if not raw or ':' not in raw:
            continue
        k, _, v = raw.partition(':')
        props.append((k.strip(), v.strip()))
    return props

def conv_props(props):
    """Return a dict of web CSS properties for a Panorama property list."""
    web = {}
    filters = []
    trans = {}

    def one(p, v):
        v = v.strip()
        vl = v.lower()
        pl = p.lower()
        if pl == 'flow-children':
            web['display'] = 'flex'
            web['flex-direction'] = {'down': 'column', 'right': 'row'}.get(vl, 'column')
        elif pl == 'horizontal-align':
            web['align-self'] = {'left': 'flex-start', 'right': 'flex-end',
                                 'center': 'center'}.get(vl, 'flex-start')
        elif pl == 'vertical-align':
            web['align-self'] = {'top': 'flex-start', 'bottom': 'flex-end',
                                 'center': 'center'}.get(vl, 'flex-start')
        elif pl in ('width', 'height'):
            if 'fit-children' in vl:
                web[pl] = 'fit-content'
            else:
                web[pl] = v
        elif pl == 'visibility':
            web['display'] = 'none' if vl == 'hidden' else 'block'
        elif pl == 'position':
            m = re.match(r'absolute\(\s*([^,]+)\s*,\s*([^)]+)\)', v)
            if m:
                web['position'] = 'absolute'
                web['left'] = m.group(1)
                web['top'] = m.group(2)
            elif vl.startswith('absolute'):
                web['position'] = 'absolute'
        elif pl == 'brightness':
            filters.append(f'brightness({v})')
        elif pl == 'blur':
            filters.append(f'blur({v})')
        elif pl == 'saturate':
            filters.append(f'saturate({v})')
        elif pl == 'transition-property':
            trans['p'] = v
        elif pl == 'transition-duration':
            trans['d'] = v
        elif pl == 'transition-timing-function':
            trans['t'] = v
        elif pl == 'background-color':
            web[pl] = v
        elif pl == 'background-image':
            m = re.match(r'url\(\s*"?(s2r://[^")]+)"?\s*\)', v, re.I)
            if m:
                path = m.group(1).replace('s2r://panorama/images/', 'icons/').replace('s2r://', '')
                web['background-image'] = f'url("{path}")'
                web['background-size'] = '100% 100%'
            else:
                web[pl] = v
        elif pl == 'box-shadow':
            web[pl] = re.sub(r'^fill\s+', 'inset ', v, flags=re.I)
        elif pl in PANO_DROP:
            pass
        else:
            web[pl] = v

    for p, v in props:
        one(p, v)
    if trans and 'p' in trans:
        web['transition'] = f"{trans['p']} {trans.get('d', '0.2s')} {trans.get('t', 'ease')}"
    if filters:
        web['filter'] = ' '.join(filters)
    return web

def convert_css(text):
    # collect @define name: value; substitutions first
    defines = {}
    for m in re.finditer(r'@define\s+([A-Za-z0-9_]+)\s*:\s*([^;]+);', text):
        defines[m.group(1)] = m.group(2).strip()
    def subst(v):
        v2 = v
        for name, val in defines.items():
            v2 = re.sub(r'\b' + re.escape(name) + r'\b', val, v2)
        return v2
    css_out = []
    for header, body in find_blocks(text):
        hl = header.strip()
        if hl.startswith('@keyframes'):
            name = hl.split(None, 1)[1].strip().strip("'\"")
            frames = []
            for fh, fb in find_blocks(body):
                pct = fh.strip().strip("'\"")
                pct = {'from': '0%', 'to': '100%'}.get(pct, pct)
                w = conv_props([(k, subst(v)) for k, v in parse_props(fb)])
                if w:
                    frames.append(f'    {pct} {{ ' + ' '.join(f'{k}: {v};' for k, v in w.items()) + ' }')
            if frames:
                css_out.append(f'@keyframes {name} {{\n' + '\n'.join(frames) + '\n}')
            continue
        if hl.startswith('@') or not hl:
            continue
        w = conv_props([(k, subst(v)) for k, v in parse_props(body)])
        if not w:
            continue
        body_txt = '\n'.join(f'    {k}: {v};' for k, v in w.items())
        css_out.append(f'{hl} {{\n{body_txt}\n}}')
    return '\n'.join(css_out)

# ---------------------------------------------------------------- icons map
ICONS = {
    'logo':   'icons/ui/csgologo.svg',
    'play':   'icons/ui/play_circle.svg',
    'inv':    'icons/ui/inventory.svg',
    'watch':  'icons/ui/watch_tv.svg',
    'stats':  'icons/ui/stats_logo.svg',
    'settings': 'icons/ui/settings.svg',
    'quit':   'icons/ui/power.svg',
    'bot':    'icons/ui/bot.svg',
    'back':   'icons/ui/back.svg',
}

def copy_icons(images_dir, out_dir, html_text, fallbacks=()):
    """Copy every panorama icon referenced by the HTML.

    Order: depot loose images dir (images_dir/<url>), then fallback roots
    laid out as <root>/materials/panorama/images/<url> (depot-extracted tree
    or the Juknum/counter-strike-icons mirror clone).
    """
    odir = os.path.join(out_dir, 'icons')
    os.makedirs(odir, exist_ok=True)
    missing = []
    for url in set(re.findall(r'icons/([A-Za-z0-9_/.-]+\.svg)', html_text)):
        dst = os.path.join(odir, url)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        # url is relative to panorama/images/icons/ (regex strips that prefix)
        src = os.path.join(images_dir, 'icons', url) if images_dir and os.path.isdir(images_dir) else None
        if not (src and os.path.isfile(src)):
            for root in fallbacks:
                cand = os.path.join(root, 'materials', 'panorama', 'images', 'icons', url)
                if os.path.isfile(cand):
                    src = cand
                    break
        if src and os.path.isfile(src):
            shutil.copy2(src, dst)
        else:
            missing.append(url)
    # s2r:// urls converted by the css builder
    return missing

# ---------------------------------------------------------------- html
HTML = """<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
<title>CS:GO</title>
<link rel="stylesheet" href="menu.css">
<style>
/* ---- mobile glue (panorama stylesheet governs the look; this only wires
   the panels together — kept minimal on purpose) ---- */
html,body{margin:0;padding:0;height:100%;overflow:hidden;background:#10131a;
  font-family:'Stratum2 BB','Stratum2',sans-serif-condensed,sans-serif;color:#ececec;}
#app{display:flex;height:100%;width:100%;}
#navbar{display:flex;flex-direction:column;align-items:center;
  width:96px;min-width:96px;height:100%;
  background:rgba(15,17,22,0.92);border-right:1px solid rgba(212,212,212,0.05);
  padding:12px 0 8px 0;box-sizing:border-box;z-index:3;}
#navbar .navbar-spacer{flex:1 1 auto;}
.navbtn{width:64px;height:64px;margin:6px 0;display:flex;align-items:center;justify-content:center;
  background:transparent;border:0;cursor:pointer;opacity:0.92;position:relative;
  transition:background-color .15s ease, opacity .15s ease;border-radius:4px;}
.navbtn{display:flex;flex-direction:column;align-items:center;justify-content:center;gap:2px;}
.navbtn img{width:32px;height:32px;}
.navbtn .lbl{font-size:9px;letter-spacing:1px;color:#9aa4b1;}
.navbtn:hover,.navbtn:active{background:rgba(224,168,64,0.14);opacity:1;}
.navbtn.active{background:rgba(224,168,64,0.22);}
#content{flex:1 1 auto;display:flex;flex-direction:column;overflow:hidden;position:relative;}
.page{display:none;flex:1 1 auto;overflow-y:auto;padding:24px 28px;}
.page.active{display:block;}
.page h2{margin:6px 0 18px 0;font-size:clamp(18px,3.4vw,26px);font-weight:700;
  letter-spacing:2px;color:#e6a33e;text-transform:uppercase;}
.mapgrid{display:grid;grid-template-columns:repeat(auto-fill,minmax(168px,1fr));gap:14px;}
.maptile{position:relative;height:96px;border-radius:6px;overflow:hidden;cursor:pointer;
  background:#1b212b center/cover no-repeat;border:1px solid rgba(212,212,212,0.10);
  transition:border-color .15s ease, transform .12s ease;display:flex;align-items:flex-end;}
.maptile:hover{border-color:rgba(224,168,64,0.7);transform:translateY(-2px);}
.maptile .name{padding:8px 10px;width:100%;font-weight:700;letter-spacing:1px;
  text-transform:uppercase;font-size:14px;
  background:linear-gradient(to bottom, rgba(16,19,26,0.0), rgba(16,19,26,0.92));}
.maptile .tag{position:absolute;top:6px;right:8px;font-size:10px;color:#9aa4b1;}
.optrow{display:flex;align-items:center;gap:14px;margin:14px 0;max-width:560px;}
.optrow label{flex:0 0 190px;color:#c3cad4;font-size:14px;letter-spacing:1px;}
.optrow input[type=range]{flex:1 1 auto;accent-color:#e6a33e;}
.optrow .val{flex:0 0 64px;text-align:right;color:#e6a33e;font-weight:700;}
.btnrow{margin-top:22px;display:flex;gap:12px;flex-wrap:wrap;}
.panobtn{background:rgba(224,168,64,0.92);color:#14171d;border:0;border-radius:4px;
  padding:12px 26px;font-size:15px;font-weight:700;letter-spacing:2px;cursor:pointer;
  text-transform:uppercase;transition:background-color .15s ease;}
.panobtn:hover{background:#f2b954;}
.panobtn.ghost{background:rgba(224,168,64,0.10);color:#e6a33e;}
.news{position:absolute;right:24px;bottom:20px;width:min(320px,38%);background:rgba(15,17,22,0.85);
  border:1px solid rgba(212,212,212,0.08);border-radius:6px;padding:14px 16px;z-index:2;}
.news h3{margin:0 0 8px 0;color:#e6a33e;font-size:13px;letter-spacing:2px;}
.news p{margin:4px 0;font-size:12px;color:#b7bfc9;line-height:1.45;}
#boot{position:absolute;inset:0;display:flex;align-items:center;justify-content:center;
  color:#6c7684;font-size:14px;letter-spacing:3px;}
@media (max-width:640px){
  #navbar{width:64px;min-width:64px;}
  .navbtn{width:52px;height:52px;} .navbtn img{width:26px;height:26px;}
  .news{display:none;}
  .optrow label{flex-basis:120px;font-size:12px;}
}
</style>
</head>
<body>
<div id="app">
  <div id="navbar">
    <button class="navbtn" id="nav-home" title="Home"><img src="icons/ui/csgologo.svg" onerror="this.style.display='none'"><span class="lbl">CS:GO</span></button>
    <button class="navbtn active" id="nav-play" title="Play"><img src="icons/ui/play_circle.svg"></button>
    <button class="navbtn" id="nav-inv" title="Inventory"><img src="icons/ui/inventory.svg"></button>
    <button class="navbtn" id="nav-watch" title="Watch"><img src="icons/ui/watch_tv.svg" onerror="this.style.display='none'"><span class="lbl">WATCH</span></button>
    <button class="navbtn" id="nav-stats" title="Stats"><img src="icons/ui/stats_logo.svg" onerror="this.style.display='none'"><span class="lbl">STATS</span></button>
    <div class="navbar-spacer"></div>
    <button class="navbtn" id="nav-settings" title="Options"><img src="icons/ui/settings.svg" onerror="this.style.display='none'"><span class="lbl">OPTIONS</span></button>
    <button class="navbtn" id="nav-quit" title="Quit"><img src="icons/ui/power.svg" onerror="this.style.display='none'"><span class="lbl">QUIT</span></button>
  </div>
  <div id="content">
    <div id="boot">LOADING PANORAMA UI…</div>

    <div class="page active" id="page-play">
      <h2>Offline With Bots — Competitive</h2>
      <div class="mapgrid" id="mapgrid"></div>
      <div class="optrow">
        <label>Bot quota</label>
        <input type="range" id="bots" min="0" max="10" step="1" value="6">
        <div class="val" id="botsval">6</div>
      </div>
      <div class="optrow">
        <label>Sensitivity</label>
        <input type="range" id="sens" min="5" max="80" step="1" value="25">
        <div class="val" id="sensval">2.5</div>
      </div>
      <div class="btnrow">
        <button class="panobtn" id="btn-start">Start Match</button>
        <button class="panobtn ghost" id="btn-console">Console</button>
      </div>
    </div>

    <div class="page" id="page-settings">
      <h2>Options</h2>
      <div class="optrow">
        <label>Resolution</label>
        <select id="res">
          <option value="960x540">960 × 540 (fast)</option>
          <option value="1280x720" selected>1280 × 720</option>
          <option value="1600x900">1600 × 900</option>
          <option value="1920x1080">1920 × 1080</option>
        </select>
      </div>
      <div class="optrow">
        <label>FPS limit</label>
        <select id="fps">
          <option value="30">30</option>
          <option value="60" selected>60</option>
          <option value="90">90</option>
          <option value="120">120</option>
          <option value="0">Unlimited</option>
        </select>
      </div>
      <div class="optrow">
        <label>Sensitivity</label>
        <input type="range" id="sens2" min="5" max="80" step="1" value="25">
        <div class="val" id="sens2val">2.5</div>
      </div>
      <div class="optrow">
        <label>Touch look speed</label>
        <input type="range" id="look" min="5" max="60" step="1" value="18">
        <div class="val" id="lookval">1.8</div>
      </div>
      <div class="btnrow">
        <button class="panobtn" id="btn-save">Save</button>
      </div>
    </div>

    <div class="page" id="page-inventory">
      <h2>Inventory</h2>
      <p style="color:#8b95a3">Inventory is server-side (Steam) and is not available in the offline port.</p>
    </div>
    <div class="page" id="page-watch">
      <h2>Watch</h2>
      <p style="color:#8b95a3">GOTV streams are not available offline.</p>
    </div>
    <div class="page" id="page-stats">
      <h2>Stats</h2>
      <p style="color:#8b95a3">Match history requires Steam networking.</p>
    </div>

    <div class="news">
      <h3>NEWS</h3>
      <p>csARM — CS:GO legacy (1.38.8.1) on Android.</p>
      <p>Panorama main menu · full content · touch controls.</p>
      <p>Tap PLAY, pick a map, START MATCH.</p>
    </div>
  </div>
</div>
<script>
var MAPS = [
  ['de_mirage','Mirage'],['de_dust2','Dust II'],['de_inferno','Inferno'],
  ['de_train','Train'],['de_nuke','Nuke'],['de_overpass','Overpass'],
  ['de_vertigo','Vertigo'],['cs_office','Office']
];
var grid = document.getElementById('mapgrid');
MAPS.forEach(function(m){
  var t = document.createElement('div');
  t.className = 'maptile';
  t.dataset.map = m[0];
  t.innerHTML = '<div class="name">' + m[1] + '</div><div class="tag">' + m[0] + '</div>';
  t.onclick = function(){ if (window.Android) Android.selectMap(m[0]); highlight(t); };
  grid.appendChild(t);
});
function highlight(el){ Array.prototype.forEach.call(document.querySelectorAll('.maptile'),function(x){x.style.borderColor='rgba(212,212,212,0.10)';}); el.style.borderColor='rgba(224,168,64,0.9)'; selected=el; }
var selected=null;
function nav(id,page){
  Array.prototype.forEach.call(document.querySelectorAll('.navbtn'),function(b){b.classList.remove('active');});
  document.getElementById(id).classList.add('active');
  Array.prototype.forEach.call(document.querySelectorAll('.page'),function(p){p.classList.remove('active');});
  document.getElementById(page).classList.add('active');
}
nav('nav-play','page-play');
document.getElementById('nav-play').onclick=function(){nav('nav-play','page-play');};
document.getElementById('nav-inv').onclick=function(){nav('nav-inv','page-inventory');};
document.getElementById('nav-watch').onclick=function(){nav('nav-watch','page-watch');};
document.getElementById('nav-stats').onclick=function(){nav('nav-stats','page-stats');};
document.getElementById('nav-settings').onclick=function(){nav('nav-settings','page-settings');};
document.getElementById('nav-quit').onclick=function(){ if (window.Android) Android.quitGame(); };
document.getElementById('nav-home').onclick=function(){nav('nav-play','page-play');};
var bots=document.getElementById('bots'), sens=document.getElementById('sens'),
    sens2=document.getElementById('sens2'), look=document.getElementById('look');
bots.oninput=function(){document.getElementById('botsval').textContent=bots.value;};
sens.oninput=function(){document.getElementById('sensval').textContent=(sens.value/10).toFixed(1); sens2.value=sens.value; document.getElementById('sens2val').textContent=(sens2.value/10).toFixed(1);};
sens2.oninput=function(){document.getElementById('sens2val').textContent=(sens2.value/10).toFixed(1); sens.value=sens2.value; document.getElementById('sensval').textContent=(sens.value/10).toFixed(1);};
look.oninput=function(){document.getElementById('lookval').textContent=(look.value/10).toFixed(1);};
document.getElementById('btn-start').onclick=function(){
  if (window.Android) Android.startMatch(
    selected ? selected.dataset.map : 'de_mirage',
    parseInt(bots.value),
    parseFloat((sens.value/10).toFixed(1)),
    parseInt(look.value));
};
document.getElementById('btn-save').onclick=function(){
  if (window.Android) Android.saveOptions(
    document.getElementById('res').value,
    parseInt(document.getElementById('fps').value),
    parseFloat((sens2.value/10).toFixed(1)),
    parseFloat((look.value/10).toFixed(1)));
};
document.getElementById('btn-console').onclick=function(){ if (window.Android) Android.toggleConsole(); };
window.addEventListener('load',function(){ var b=document.getElementById('boot'); if(b) b.style.display='none'; if(window.Android) Android.menuReady(); });
</script>
</body>
</html>
"""

def main():
    pano_arg = sys.argv[1] if len(sys.argv) > 1 else '/tmp/pano'
    images_dir = sys.argv[2] if len(sys.argv) > 2 else ''
    out_dir = sys.argv[3] if len(sys.argv) > 3 else 'panorama_menu'
    os.makedirs(out_dir, exist_ok=True)

    # the TrevenT dump nests the tree twice: <repo>/panorama/panorama/...
    pano_src = pano_arg
    for cand in (pano_arg,
                 os.path.join(pano_arg, 'panorama'),
                 os.path.join(pano_arg, 'panorama', 'panorama')):
        if os.path.isfile(os.path.join(cand, 'styles', 'mainmenu.css')):
            pano_src = cand
            break
    print('panorama src:', pano_src)

    css = []
    for name in ('csgostyles.css', 'mainmenu.css'):
        p = os.path.join(pano_src, 'styles', name)
        if os.path.isfile(p):
            css.append(f'/* ==== {name} (Panorama -> web bridge) ==== */\n'
                       + convert_css(open(p, encoding='utf-8', errors='replace').read()))
    # link buttons into the panorama stylesheet
    css.append("""
/* ==== csARM navbar wiring (panorama classes) ==== */
.mainmenu-navbar-container{position:relative;}
.navbtn img{filter:brightness(1.15);}
""")
    open(os.path.join(out_dir, 'menu.css'), 'w', encoding='utf-8').write('\n\n'.join(css))

    open(os.path.join(out_dir, 'index.html'), 'w', encoding='utf-8').write(HTML)

    missing = []
    if images_dir and os.path.isdir(images_dir):
        missing = copy_icons(images_dir, out_dir, HTML, fallbacks=sys.argv[4:])
    else:
        missing = copy_icons('', out_dir, HTML, fallbacks=sys.argv[4:])
    print('panorama menu built:', out_dir)
    print('css bytes:', os.path.getsize(os.path.join(out_dir, 'menu.css')),
          'html bytes:', os.path.getsize(os.path.join(out_dir, 'index.html')))
    n_icons = sum(len(fs) for _, _, fs in os.walk(os.path.join(out_dir, 'icons')))
    print('icons copied:', n_icons)
    if missing:
        print('missing icons (labels remain as fallback):')
        for m in missing[:12]:
            print('  -', m)

if __name__ == '__main__':
    main()
