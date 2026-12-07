// Dev-only test: npm install --prefix .build/reader-tests --no-save --ignore-scripts jsdom@27.2.0
const fs = require('node:fs');
const path = require('node:path');
const assert = require('node:assert/strict');
const root = path.resolve(__dirname, '../..');
const {JSDOM} = require(path.join(root, '.build/reader-tests/node_modules/jsdom'));
const palettes = {
  graphite: {background:'#1c1c1c', surface:'#282828', raised:'#333333', text:'#f2f2f2', secondary:'#bdbdbd', accent:'#d0d0d0', border:'#585858', selection:'#535353'},
  midnight: {background:'#111b29', surface:'#182638', raised:'#20344d', text:'#eef5ff', secondary:'#b5c9df', accent:'#9acbff', border:'#46627f', selection:'#31557a'},
  forest: {background:'#121e17', surface:'#1c2a21', raised:'#263b2d', text:'#edf6ef', secondary:'#b8cfbe', accent:'#9dd6ac', border:'#485e4e', selection:'#395a43'},
  plum: {background:'#211824', surface:'#2e2133', raised:'#3f2c45', text:'#f8eff9', secondary:'#d5bfd9', accent:'#e8baf2', border:'#654e6c', selection:'#5e3c68'},
};
const rgb = hex => `rgb(${[1,3,5].map(index => parseInt(hex.slice(index, index + 2), 16)).join(', ')})`;
const purifierScript = fs.readFileSync(path.join(root, 'Resources/ReadingView/purify.min.js'), 'utf8');
const readerScript = fs.readFileSync(path.join(root, 'Resources/ReadingView/reader.js'), 'utf8');
const newReadingWindow = (themeID, theme = palettes[themeID]) => {
  const variables = Object.entries(theme).map(([key, value]) => `--reading-${key}: ${value};`).join(' ');
  const shell = `<!doctype html><html data-theme="${themeID}"><head><style>:root { ${variables} }</style></head><body><article id="translation"></article></body></html>`;
  const {window} = new JSDOM(shell, {runScripts: 'outside-only', url: 'https://reading.invalid/'});
  window.eval(purifierScript);
  window.eval(readerScript);
  return [window, window.document.getElementById('translation')];
};
const [window, target] = newReadingWindow('graphite');
window.selectionTranslatorRender({html: null, text: '<img src=x onerror="evil()">\nPlain text'});
assert.equal(target.textContent, '<img src=x onerror="evil()">\nPlain text');
assert.equal(target.querySelector('img'), null);
assert.equal(target.querySelector('pre').style.backgroundColor, 'transparent');
window.selectionTranslatorRender({html: `<html><head><style>.original-bold {font-weight:700}</style></head><body>
<p class="original-bold" style="font-style:italic">Hello <strong>world</strong></p><ol><li>One</li><li>Two</li></ol>
<pre><code>some code</code></pre><a href="https://example.test/" title="Link">label</a>
<script>globalThis.evil = true</script><img src="https://example.test/pixel" onerror="evil()">
<a href="javascript:evil()" data-private="secret" onclick="evil()">bad</a>
<iframe srcdoc="<script>evil()</script>"></iframe><svg onload="evil()"></svg><math><mtext>bad</mtext></math>
<form action="https://example.test"><input name="secret"><button>send</button></form>
<meta http-equiv="refresh" content="0;url=https://example.test"><base href="https://example.test/">
</body></html>`});
assert.equal(target.querySelectorAll('ol li').length, 2);
assert.equal(target.querySelector('strong').textContent, 'world');
assert.equal(target.querySelector('pre code').textContent, 'some code');
assert.equal(target.querySelector('.original-bold').style.fontStyle, 'italic');
assert.equal(target.querySelector('.original-bold').style.fontSize, 'inherit');
assert.equal(window.document.body.style.fontSize, '0.8125rem');
assert.equal(window.document.body.style.getPropertyValue('color-scheme'), 'only dark');
assert.equal(window.document.body.style.backgroundColor, rgb(palettes.graphite.background));
assert.ok(target.querySelector('style').textContent.includes('font-weight:700'));
assert.equal(target.querySelector('script,iframe,svg,math,form,input,button,meta,base'), null);
assert.equal(target.querySelector('img').hasAttribute('onerror'), false);
for (const link of target.querySelectorAll('a')) {
  assert.equal(link.hasAttribute('onclick'), false);
  assert.equal(link.hasAttribute('data-private'), false);
  assert.equal((link.getAttribute('href') || '').startsWith('javascript:'), false);
}
assert.equal(window.evil, undefined);
window.selectionTranslatorRender({html: `<style>html, body, #translation, .light-card {background:#fff!important;color:#000!important;font-size:64px!important}</style>
<div class="light-card" style="background-color:#fff!important;color:#000!important;font-size:50px!important;font-style:italic"><strong>Bold</strong><h2>Heading</h2><a href="https://example.test">Link</a><pre><code>code</code></pre></div>`});
const card = target.querySelector('.light-card');
assert.equal(card.style.backgroundColor, 'transparent');
assert.equal(card.style.getPropertyPriority('background-color'), 'important');
assert.equal(card.style.color, 'inherit');
assert.equal(card.style.getPropertyPriority('color'), 'important');
assert.equal(card.style.fontSize, 'inherit');
assert.equal(card.style.getPropertyPriority('font-size'), 'important');
assert.equal(card.style.fontStyle, 'italic');
assert.equal(target.querySelector('strong').textContent, 'Bold');
assert.equal(target.querySelector('h2').style.fontSize, '1.3em');
assert.equal(target.querySelector('a').style.color, rgb(palettes.graphite.accent));
assert.equal(target.querySelector('pre').style.backgroundColor, rgb(palettes.graphite.surface));
assert.equal(target.querySelector('code').style.fontSize, '0.96em');
assert.equal(window.document.documentElement.style.backgroundColor, rgb(palettes.graphite.background));
assert.equal(window.document.body.style.backgroundColor, rgb(palettes.graphite.background));
assert.equal(target.style.backgroundColor, 'transparent');
window.selectionTranslatorRender({text: 'Next private document', html: null});
assert.equal(target.querySelector('strong'), null);
assert.equal(target.textContent, 'Next private document');
window.close();
for (const [themeID, theme] of Object.entries(palettes)) {
  const [window, target] = newReadingWindow(themeID);
  window.selectionTranslatorRender({html: `<style>:root{--reading-background:#ffffff!important}body,.paper{background-color:#fff!important;color:#000!important;font-size:60px!important}</style>
    <div class="paper" style="background-color:#fff!important;color:#000!important;font-size:50px!important;font-style:italic"><strong>Bold</strong><ul><li>List</li></ul><h2>Heading</h2><a href="https://example.test">Link</a><pre><code>code</code></pre><mark>Marked</mark></div>`});
  assert.equal(window.document.documentElement.dataset.theme, themeID);
  for (const [key, value] of Object.entries(theme)) {
    assert.equal(window.document.documentElement.style.getPropertyValue(`--reading-${key}`), value);
    assert.equal(window.document.documentElement.style.getPropertyPriority(`--reading-${key}`), 'important');
  }
  assert.equal(window.document.body.style.backgroundColor, rgb(theme.background));
  assert.equal(window.document.body.style.color, rgb(theme.text));
  assert.equal(target.querySelector('a').style.color, rgb(theme.accent));
  assert.equal(target.querySelector('pre').style.backgroundColor, rgb(theme.surface));
  assert.equal(target.querySelector('mark').style.backgroundColor, rgb(theme.raised));
  assert.equal(target.querySelector('.paper').style.backgroundColor, 'transparent');
  assert.equal(target.querySelector('.paper').style.fontStyle, 'italic');
  assert.equal(target.querySelector('strong').textContent, 'Bold');
  assert.equal(target.querySelector('li').textContent, 'List');
  assert.equal(target.querySelector('h2').style.fontSize, '1.3em');
  assert.equal(window.document.body.style.fontSize, '0.8125rem');
  window.selectionTranslatorRender({text:'Plain result', html:null});
  assert.equal(target.textContent, 'Plain result');
  assert.equal(window.document.body.style.backgroundColor, rgb(theme.background));
  assert.equal(target.querySelector('pre').style.backgroundColor, 'transparent');
  window.close();
}
for (const invalid of [{...palettes.forest, accent:'url(https://example.test/pixel)'}, {...palettes.forest, background:'#fff'}, {}]) {
  const [window, target] = newReadingWindow('forest', invalid);
  assert.equal(window.selectionTranslatorRender({text:'Use the native fallback', html:null}), false);
  assert.equal(target.textContent, '');
  window.close();
}
console.log('Reading HTML: sanitizer, semantic formatting, four skins, compact type, light-source overrides, palette validation and document replacement passed');
