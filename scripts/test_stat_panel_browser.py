"""Run with Python Playwright, a Chromium channel and the upstream rc.3 runtime zip."""
import argparse
import re
import tarfile
import zipfile
from pathlib import Path

from playwright.sync_api import sync_playwright

ROOT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("runtime", type=Path)
parser.add_argument("--channel", default="chrome")
args = parser.parse_args()
with zipfile.ZipFile(args.runtime) as runtime:
    css = runtime.read(next(p for p in runtime.namelist() if p.endswith("/stat-dialog.module.css"))).decode()
with tarfile.open(ROOT / "vendor/mobile-layout/xiaopb-dsh-mobile-layout-0.4.12.tgz") as vendor:
    src = vendor.extractfile("package/lib/client.js").read().decode()
    mobile = re.search(r"'html\[data-dshm-mode=\"mobile\"\] \[data-dshm-stats-dialog\] \{',(.+?)'\}',", src, re.S)[0]
    mobile_css = "\n".join(re.findall(r"'([^']*)',", mobile))

with sync_playwright() as pw:
    browser = pw.chromium.launch(channel=args.channel)
    page = browser.new_page(viewport={"width": 390, "height": 760})
    page.set_content('''<html data-dshm-mode="mobile"><style>
      body{margin:0} main{height:100vh;overflow:auto} section{height:200vh}
      .chrome{position:fixed;z-index:30;top:128px;left:0;width:100%;height:60px}
      </style><main><div style="height:360px"></div><span style="anchor-name:--dsh-stat-r1">
      <button aria-haspopup="dialog" aria-expanded="false">Usage</button></span><section></section></main>
      <div class="chrome"></div><script>
      window.__ModuleLoader__={load:opts=>opts.factory().apply({effect:cb=>cb()})};
      const button=document.querySelector('button'); button.onclick=()=>{
        button.setAttribute('aria-expanded','true'); const p=document.createElement('div');
        p.setAttribute('role','dialog');p.className='panel';p.dataset.dshmStatsDialog='';
        p.style.positionAnchor='--dsh-stat-r1';p.textContent='Token usage';document.body.append(p);
      }; document.addEventListener('click',e=>{
        if(e.target!==button && !e.target.closest('[role=dialog]')) document.querySelector('.panel')?.remove();
      });</script>''')
    page.add_style_tag(content=css + mobile_css)
    page.add_script_tag(path=ROOT / "app/src/main/assets/android-plugins/chat-anchor-fallback/client.js")
    assert page.evaluate("CSS.supports('position-anchor: --x')")
    page.get_by_role("button").click()
    panel = page.get_by_role("dialog")
    for scroll in (0, 600):
        page.locator("main").evaluate("(e,y)=>e.scrollTop=y", scroll)
        page.evaluate("new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r)))")
        box, hit = panel.evaluate('''e=>{const r=e.getBoundingClientRect();return [r.toJSON(),
            e.contains(document.elementFromPoint(r.x+r.width/2,r.y+r.height/2))]}''')
        print(f"scroll={scroll} top={box['top']} bottom={box['bottom']} hit={hit}")
        assert hit and 0 <= box['top'] < box['bottom'] <= 760
        if not scroll:
            initial = box['top']
        else:
            assert abs(box['top'] - initial) <= 1
    panel.click()
    assert panel.count() == 1
    page.mouse.click(5, 700)
    assert panel.count() == 0
    page.locator("main").evaluate("e=>e.scrollTop=0")
    page.get_by_role("button").click()
    assert panel.evaluate("e=>getComputedStyle(e).zIndex") == "1200"
    panel.evaluate("e=>e.setAttribute('aria-modal','true')")
    assert panel.evaluate("e=>getComputedStyle(e).zIndex") != "1200"
    panel.evaluate("e=>{e.removeAttribute('aria-modal');e.style.positionAnchor='--unrelated'}")
    assert panel.evaluate("e=>getComputedStyle(e).zIndex") != "1200"
    panel.evaluate("e=>{e.style.positionAnchor='--dsh-stat-r1'; document.documentElement.removeAttribute('data-dshm-mode')}")
    page.set_viewport_size({"width": 1024, "height": 760})
    assert panel.evaluate("e=>getComputedStyle(e).positionAnchor") == "--dsh-stat-r1"
    print("PASS: pinned on mobile; panel clicks, dismissal, modal exclusion and desktop anchor")
