/* Trusted native-client-world code. Clipboard/model HTML is always sanitized. */
(() => {
  const tags = ['p','div','span','br','hr','b','strong','i','em','u','s','del','mark','small','big',
    'sub','sup','code','pre','blockquote','h1','h2','h3','h4','h5','h6','ul','ol','li','a',
    'table','thead','tbody','tfoot','tr','td','th','caption','colgroup','col','font','style','img'];
  const attrs = ['style','class','dir','lang','title','href','src','alt','width','height',
    'start','value','colspan','rowspan','align','color','face','size'];
  // Compatibility fallback only. The native client supplies the selected palette
  // from TranslatorCore; never accept arbitrary CSS values in the palette.
  const defaultPalette = {background:'#11131c', surface:'#1a2030', raised:'#25243b', text:'#e7eaf3', secondary:'#b4bdcf', accent:'#adb5ff', border:'#343c50', selection:'#46527b'};
  const paletteFor = (payload) => {
    const palette = payload.theme;
    return palette && Object.keys(defaultPalette).every(key => typeof palette[key] === 'string' && /^#[0-9a-f]{6}$/i.test(palette[key])) ? palette : defaultPalette;
  };
  // Preserve semantic formatting/weights, but not a copied app's light canvas,
  // black text or oversized fonts. Inline !important also beats copied CSS rules
  // and inline !important declarations without changing the saved rich result.
  const applyReadingTheme = (target, payload) => {
    const palette = paletteFor(payload);
    document.documentElement.dataset.theme = ['graphite','midnight','forest','plum'].includes(payload.themeID) ? payload.themeID : 'graphite';
    for (const key of Object.keys(defaultPalette)) {
      document.documentElement.style.setProperty(`--reading-${key}`, palette[key], 'important');
    }
    for (const root of [document.documentElement, document.body]) {
      root.style.setProperty('color-scheme', 'only dark', 'important');
      root.style.setProperty('background-color', palette.background, 'important');
      root.style.setProperty('background-image', 'none', 'important');
      root.style.setProperty('color', palette.text, 'important');
      root.style.setProperty('-webkit-text-fill-color', 'currentColor', 'important');
      root.style.setProperty('line-height', '1.6', 'important');
    }
    document.documentElement.style.setProperty('font-size', '100%', 'important');
    document.body.style.setProperty('font-size', '0.8125rem', 'important');
    target.style.setProperty('font-size', 'inherit', 'important');
    target.style.setProperty('color', palette.text, 'important');
    target.style.setProperty('background-color', 'transparent', 'important');
    target.style.setProperty('background-image', 'none', 'important');
    target.style.setProperty('line-height', 'inherit', 'important');
    const sizes = {H1:'1.5em', H2:'1.3em', H3:'1.15em', H4:'1.05em', H5:'1em', H6:'1em', SMALL:'.88em', SUB:'.8em', SUP:'.8em', CODE:'.96em'};
    for (const element of target.querySelectorAll('*')) {
      element.style.setProperty('color', element.tagName === 'A' ? palette.accent : 'inherit', 'important');
      element.style.setProperty('-webkit-text-fill-color', 'currentColor', 'important');
      const codeSurface = element.tagName === 'CODE' || (element.tagName === 'PRE' && !element.classList.contains('plain-result'));
      let background = 'transparent';
      if (codeSurface) background = palette.surface;
      else if (element.tagName === 'MARK') background = palette.raised;
      element.style.setProperty('background-color', background, 'important');
      element.style.setProperty('background-image', 'none', 'important');
      element.style.setProperty('font-size', sizes[element.tagName] || 'inherit', 'important');
      element.style.setProperty('line-height', 'inherit', 'important');
      element.style.setProperty('text-decoration-color', 'currentColor', 'important');
      element.style.setProperty('border-color', palette.border, 'important');
    }
  };
  globalThis.selectionTranslatorRender = (payload) => {
    const target = document.querySelector('#translation');
    if (!target) return false;
    if (typeof payload.html !== 'string') {
      const text = document.createElement('pre');
      text.className = 'plain-result';
      text.textContent = String(payload.text || 'Waiting for translation…');
      target.replaceChildren(text);
      applyReadingTheme(target, payload);
      return true;
    }
    if ('setHTML' in Element.prototype) {
      target.setHTML(payload.html, {sanitizer: {elements: tags, attributes: attrs}});
    } else {
      if (!globalThis.DOMPurify) throw new Error('Bundled HTML sanitizer unavailable');
      const fragment = DOMPurify.sanitize(payload.html, {
        RETURN_DOM_FRAGMENT: true, FORCE_BODY: true,
        ALLOWED_TAGS: tags, ALLOWED_ATTR: attrs,
        ALLOW_ARIA_ATTR: false, ALLOW_DATA_ATTR: false,
        FORBID_TAGS: ['script','iframe','object','embed','svg','math','form','input','button','meta','base','link'],
        ALLOWED_URI_REGEXP: /^(?:(?:https?|mailto):|#|data:image\/(?:png|jpeg|gif|webp);base64,)/i,
      });
      // Move parsed nodes directly: no serialization/innerHTML re-parsing.
      target.replaceChildren(fragment);
    }
    applyReadingTheme(target, payload);
    return true;
  };
})();
