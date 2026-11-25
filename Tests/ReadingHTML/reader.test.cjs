// Dev-only test: npm install --prefix .build/reader-tests --no-save --ignore-scripts jsdom@27.2.0
const fs = require('node:fs');
const path = require('node:path');
const assert = require('node:assert/strict');
const root = path.resolve(__dirname, '../..');
const {JSDOM} = require(path.join(root, '.build/reader-tests/node_modules/jsdom'));
const dom = new JSDOM('<!doctype html><html><body><article id="translation"></article></body></html>', {
  runScripts: 'outside-only', url: 'https://reading.invalid/'
});
const window = dom.window;
window.eval(fs.readFileSync(path.join(root, 'Resources/ReadingView/purify.min.js'), 'utf8'));
window.eval(fs.readFileSync(path.join(root, 'Resources/ReadingView/reader.js'), 'utf8'));
const target = window.document.getElementById('translation');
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
assert.equal(window.document.body.style.backgroundColor, 'rgb(17, 19, 28)');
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
assert.equal(target.querySelector('a').style.color, 'rgb(173, 181, 255)');
assert.equal(target.querySelector('pre').style.backgroundColor, 'rgb(26, 32, 48)');
assert.equal(target.querySelector('code').style.fontSize, '0.96em');
assert.equal(window.document.documentElement.style.backgroundColor, 'rgb(17, 19, 28)');
assert.equal(window.document.body.style.backgroundColor, 'rgb(17, 19, 28)');
assert.equal(target.style.backgroundColor, 'transparent');
window.selectionTranslatorRender({text: 'Next private document', html: null});
assert.equal(target.querySelector('strong'), null);
assert.equal(target.textContent, 'Next private document');
const palettes = {
  graphite: {background:'#11131c', surface:'#1a2030', raised:'#25243b', text:'#e7eaf3', secondary:'#b4bdcf', accent:'#adb5ff', border:'#343c50', selection:'#46527b'},
  midnight: {background:'#0b1628', surface:'#142641', raised:'#1d3557', text:'#e8f1ff', secondary:'#afc2dc', accent:'#8fc7ff', border:'#324f73', selection:'#315a8b'},
  forest: {background:'#0f1c18', surface:'#192f27', raised:'#244236', text:'#e5f4ec', secondary:'#adc9ba', accent:'#8ee0bb', border:'#345646', selection:'#2c634f'},
  plum: {background:'#201322', surface:'#32203a', raised:'#49304e', text:'#f5e8f7', secondary:'#ccb6d1', accent:'#e3b0f0', border:'#614369', selection:'#704e7d'},
};
const rgb = hex => `rgb(${[1,3,5].map(index => parseInt(hex.slice(index, index + 2), 16)).join(', ')})`;
for (const [themeID, theme] of Object.entries(palettes)) {
  window.selectionTranslatorRender({themeID, theme, html: `<style>:root{--reading-background:#ffffff!important}body,.paper{background-color:#fff!important;color:#000!important;font-size:60px!important}</style>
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
  window.selectionTranslatorRender({themeID, theme, text:'Plain result', html:null});
  assert.equal(target.textContent, 'Plain result');
  assert.equal(window.document.body.style.backgroundColor, rgb(theme.background));
  assert.equal(target.querySelector('pre').style.backgroundColor, 'transparent');
}
for (const theme of [{...palettes.forest, accent:'url(https://example.test/pixel)'}, {...palettes.forest, background:'#fff'}, {}, null]) {
  window.selectionTranslatorRender({theme, text:'Safe fallback', html:null});
  assert.equal(window.document.body.style.backgroundColor, rgb(palettes.graphite.background));
  assert.equal(window.document.body.style.color, rgb(palettes.graphite.text));
}
dom.window.close();
console.log('Reading HTML: sanitizer, semantic formatting, four skins, compact type, light-source overrides, palette validation and document replacement passed');
