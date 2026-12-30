// page.js -- runs in every frame of every page, in a world of its own that the page cannot see.
(() => {
  const tell = (m) => webkit.messageHandlers.periscope.postMessage(m);
  const pickers = ['date', 'time', 'datetime-local', 'month', 'week', 'color'];
  let link = '', cursor = 0, menus = new Map(), next = 1;

  // Scrollers are the client's.
  const hide = () => {
    const s = document.createElement('style');
    s.textContent = 'html::-webkit-scrollbar{display:none}';
    (document.head || document.documentElement)?.append(s);
  };
  if (window === top) hide();

  addEventListener('mousemove', (e) => {
    const t = e.composedPath()[0];
    if (!(t instanceof Element)) return;
    const a = t.closest('a[href]'), css = getComputedStyle(t).cursor;
    const typing = t.matches('textarea,input:not([type=button]):not([type=submit]):not([type=checkbox]):not([type=radio]):not([type=reset]):not([type=file]):not([type=range])') || t.isContentEditable;
    const c = css === 'pointer' || (a && css === 'auto') ? 1 : css === 'text' || (typing && css === 'auto') ? 2 : 0;
    const l = a ? String(a.href) : '';
    if (c !== cursor) tell({ cursor: cursor = c });
    if (l !== link) tell({ link: link = l });
  }, true);

  // Menus and pickers would open on the Mac's screen.
  addEventListener('mousedown', (e) => {
    const t = e.composedPath()[0];
    if (!(t instanceof Element)) return;
    const select = t.closest('select');
    if (select && !select.multiple && select.size < 2) {
      e.preventDefault();
      if (select.disabled) return;
      select.focus();
      const id = next++, r = select.getBoundingClientRect();
      menus.clear();
      menus.set(id, select);
      tell({ menu: id, dx: r.left - e.clientX, dy: r.top - e.clientY, w: r.width, h: r.height,
             selected: select.selectedIndex,
             items: [...select.options].slice(0, 500).map((o) => ({ text: o.label.slice(0, 200), on: !o.disabled })) });
    } else if (t.matches('input') && (pickers.includes(t.type) || t.list)) {
      e.preventDefault();
      t.focus();
    }
  }, true);
  addEventListener('keydown', (e) => {
    const t = e.composedPath()[0];
    if (t instanceof HTMLSelectElement && !t.multiple && (e.key === ' ' || e.key === 'Enter')) e.preventDefault();
  }, true);

  globalThis.periscope = {
    choose(id, index) {
      const s = menus.get(id);
      menus.delete(id);
      if (!s || index >= s.options.length || s.options[index].disabled || s.selectedIndex === index) return;
      s.selectedIndex = index;
      s.dispatchEvent(new Event('input', { bubbles: true }));
      s.dispatchEvent(new Event('change', { bubbles: true }));
    },
    selection() {
      let d = document;
      for (;;) {
        const a = d.activeElement;
        if (a && a.shadowRoot) { d = a.shadowRoot; continue; }
        if (a && (a instanceof HTMLTextAreaElement || a instanceof HTMLInputElement)) {
          if (a.type === 'password') return '';
          try { return a.value.substring(a.selectionStart, a.selectionEnd); } catch { return ''; }
        }
        return String(getSelection());
      }
    },
    where() {
      const d = document.scrollingElement || document.documentElement;
      return d ? [Math.round(scrollX), Math.round(scrollY), d.scrollWidth, d.scrollHeight] : [0, 0, 0, 0];
    },
  };
})();
