/*
 * Agent browser page script: element snapshot, hit-testing, page text and synthetic input.
 *
 * Adapted from Mika (https://github.com/wangzan101/Mika), app/src/main/assets/web/page.js at
 * revision a40f6a98. Copyright 2026 wangzan101. Licensed under the Apache License, Version 2.0
 * (http://www.apache.org/licenses/LICENSE-2.0).
 * NearSide modifications: reshaped to the API in docs/browser-tools.md (interactive-only snapshot with
 * form grouping and submit flags, resolve/reveal/focus/clear/value/read/mark/barrier), wider
 * sensitive-field detection, synthetic tap/text/key/scroll for hosts without native input
 * injection; the DevTools, script-sandbox, digest, lazy-scroll and download helpers were removed.
 *
 * The whole file is one function expression. The host calls it with a random name and secret at
 * document start: the page is left with one frozen, non-configurable bridge function, and only the
 * secret yields the API. All state lives in this closure; nothing is written to the DOM. The script
 * works in an isolated content world and in the page's main world. Coordinates are CSS pixels of
 * the top-level viewport.
 */
(function (NAME, SECRET) {
  'use strict';
  var W = window;
  var D = document;
  if (Object.prototype.hasOwnProperty.call(W, NAME)) return true;
  // Top document only: same-origin frames are reached from here, cross-origin ones get no bridge.
  if (W.top !== W) return true;

  // Capture the original entry points now (at document start no page script has run yet), so later
  // changes to the page's globals and prototypes do not reach the code below.
  var FP = Function.prototype;
  var uncurry = FP.bind.bind(FP.call);
  function getter(proto, name) { return uncurry(Object.getOwnPropertyDescriptor(proto, name).get); }
  function setter(proto, name) { return uncurry(Object.getOwnPropertyDescriptor(proto, name).set); }
  function optional(fn) { try { return fn(); } catch (e) { return null; } }
  var I = {
    defineProperty: Object.defineProperty,
    hasOwn: uncurry(Object.prototype.hasOwnProperty),
    freeze: Object.freeze,
    String: String,
    parse: JSON.parse, stringify: JSON.stringify, apply: Reflect.apply,
    max: Math.max, min: Math.min, round: Math.round, floor: Math.floor, random: Math.random,
    parseFloat: parseFloat, parseInt: parseInt,
    MutationObserver: W.MutationObserver,
    WeakRef: typeof WeakRef === 'function' ? WeakRef : null,
    WeakSet: typeof WeakSet === 'function' ? WeakSet : null,
    weakAdd: typeof WeakSet === 'function' ? uncurry(WeakSet.prototype.add) : null,
    weakHas: typeof WeakSet === 'function' ? uncurry(WeakSet.prototype.has) : null,
    URL: W.URL,
    lower: uncurry(String.prototype.toLowerCase),
    strSlice: uncurry(String.prototype.slice),
    strReplace: uncurry(String.prototype.replace),
    strTrim: uncurry(String.prototype.trim),
    strSplit: uncurry(String.prototype.split),
    indexOf: uncurry(String.prototype.indexOf),
    charCodeAt: uncurry(String.prototype.charCodeAt),
    test: uncurry(RegExp.prototype.test),
    exec: uncurry(RegExp.prototype.exec),
    push: uncurry(Array.prototype.push),
    join: uncurry(Array.prototype.join),
    inputValue: getter(HTMLInputElement.prototype, 'value'),
    setInputValue: setter(HTMLInputElement.prototype, 'value'),
    inputType: getter(HTMLInputElement.prototype, 'type'),
    areaValue: getter(HTMLTextAreaElement.prototype, 'value'),
    setAreaValue: setter(HTMLTextAreaElement.prototype, 'value'),
    anchorHref: getter(HTMLAnchorElement.prototype, 'href'),
    localName: getter(Element.prototype, 'localName'),
    getAttribute: uncurry(Element.prototype.getAttribute),
    hasAttribute: uncurry(Element.prototype.hasAttribute),
    querySelectorAll: uncurry(Element.prototype.querySelectorAll),
    docQuerySelectorAll: uncurry(Document.prototype.querySelectorAll),
    rect: uncurry(Element.prototype.getBoundingClientRect),
    docFromPoint: uncurry(Document.prototype.elementFromPoint),
    execCommand: uncurry(Document.prototype.execCommand),
    dispatch: uncurry(EventTarget.prototype.dispatchEvent),
    addListener: uncurry(EventTarget.prototype.addEventListener),
    removeListener: uncurry(EventTarget.prototype.removeEventListener),
    focus: uncurry(HTMLElement.prototype.focus),
    blur: uncurry(HTMLElement.prototype.blur),
    click: uncurry(HTMLElement.prototype.click),
    Event: W.Event, MouseEvent: W.MouseEvent, KeyboardEvent: W.KeyboardEvent,
    PointerEvent: typeof W.PointerEvent === 'function' ? W.PointerEvent : null,
    InputEvent: typeof W.InputEvent === 'function' ? W.InputEvent : null,
    Touch: typeof W.Touch === 'function' ? W.Touch : null,
    TouchEvent: typeof W.TouchEvent === 'function' ? W.TouchEvent : null,
    requestSubmit: optional(function () { return uncurry(HTMLFormElement.prototype.requestSubmit); }),
    formSubmit: uncurry(HTMLFormElement.prototype.submit)
  };

  var MAX_ITEMS = 400;
  var MAX_VISITED = 20000;
  var MAX_FORMS = 200;
  var NAME_CHARS = 120;
  var VALUE_CHARS = 200;
  var FIELD_CHARS = 20000;
  var HREF_CHARS = 2000;
  var TITLE_CHARS = 200;
  var READ_MAX_CHARS = 400000;
  var READ_MAX_NODES = 60000;
  var SAMPLE_CHARS = 600;
  var MARK_CHARS = 100000;
  var MARK_CONTROLS = 500;
  var MAX_BARRIER_FRAMES = 20;
  var BARRIER_MIN_W = 100;
  var BARRIER_MIN_H = 50;
  var MAX_FRAME_DEPTH = 8;

  // One element table per snapshot, the last few kept: a snapshot the host takes to verify an
  // action does not invalidate the ids the model still holds.
  var MAX_SNAPSHOTS = 6;
  var snaps = {};
  var snapOrder = [];
  // Ids start at a random offset per document so an id from an earlier page is not mistaken for
  // one of this page's.
  var snapSeq = I.floor(I.random() * 9000) * 100;
  function keep(key, table) {
    I.push(snapOrder, key);
    snaps[key] = table;
    while (snapOrder.length > MAX_SNAPSHOTS) delete snaps[snapOrder.shift()];
  }

  // Inputs that ever had type=password stay password fields: a page switching one to type=text
  // ("show password") does not make its value readable here.
  var seenPassword = I.WeakSet ? new I.WeakSet() : null;
  var PASSWORD_AUTOCOMPLETE = { 'current-password': 1, 'new-password': 1 };
  var SECRET_AUTOCOMPLETE = { 'cc-number': 1, 'cc-csc': 1, 'cc-exp': 1, 'cc-exp-month': 1, 'cc-exp-year': 1, 'one-time-code': 1 };
  // Matched against the normalised name, id, autocomplete, placeholder and label of a text field.
  var SECRET_HINT = /\b(card|cc) ?(number|num|no)\b|\bcvv2?\b|\bcvc2?\b|\bcsc\b|\bcvn\b|security ?code|\bexpir|\bexp ?(date|month|year|mm|yy)\b|\botp\b|one ?time ?(code|pass|pin)|\b(verification|verify|sms|auth|authentication|2fa) ?code\b|pass ?(word|code)|\bpasswd\b|\bpwd\b|\bpin\b|卡号|安全码|有效期|验证码|校验码|动态码|密码|口令/;

  function attr(el, name) {
    var v = el && el.nodeType === 1 ? I.getAttribute(el, name) : null;
    return v == null ? '' : I.String(v);
  }
  function autocompleteTokens(el) {
    var v = attr(el, 'autocomplete');
    return v ? I.strSplit(I.lower(v), /\s+/) : [];
  }
  function hasToken(el, set) {
    var t = autocompleteTokens(el);
    for (var i = 0; i < t.length; i++) if (I.hasOwn(set, t[i])) return true;
    return false;
  }
  function markPassword(el) {
    if (!seenPassword || !el || el.nodeType !== 1 || I.localName(el) !== 'input') return;
    if (I.lower(I.String(I.inputType(el))) === 'password' || hasToken(el, PASSWORD_AUTOCOMPLETE)) I.weakAdd(seenPassword, el);
  }
  function markPasswords(root) {
    if (!root) return;
    if (root.nodeType === 1) markPassword(root);
    if (root.nodeType !== 1 && root.nodeType !== 9) return;
    var list = root.nodeType === 9 ? I.docQuerySelectorAll(root, 'input') : I.querySelectorAll(root, 'input');
    for (var i = 0; i < list.length; i++) markPassword(list[i]);
  }

  // The top document is watched from document start; a same-origin frame's document from the first
  // time it is read. One observer per document counts mutations and records password fields.
  var mutations = 0;
  var watchedDocs = I.WeakSet ? new I.WeakSet() : null;
  function watchDoc(doc) {
    if (!doc || (watchedDocs && I.weakHas(watchedDocs, doc))) return;
    if (watchedDocs) I.weakAdd(watchedDocs, doc);
    try {
      new I.MutationObserver(function (records) {
        mutations += records.length;
        for (var i = 0; i < records.length; i++) {
          var r = records[i];
          if (r.type === 'attributes') markPassword(r.target);
          else if (r.type === 'childList') for (var j = 0; j < r.addedNodes.length; j++) markPasswords(r.addedNodes[j]);
        }
      }).observe(doc, { subtree: true, childList: true, attributes: true, characterData: true });
    } catch (e) { /* without MutationObserver the count stays 0 and passwords are noted on each read */ }
    markPasswords(doc);
  }
  watchDoc(D);

  var weak = I.WeakRef
    ? function (o) { return new I.WeakRef(o); }
    : function (o) { return { deref: function () { return o; } }; };

  // ---------- helpers ----------

  function collapse(s) { return I.strTrim(I.strReplace(I.String(s == null ? '' : s), /[\s​‌‍﻿]+/g, ' ')); }
  function cut(s, n) { return s.length > n ? I.strSlice(s, 0, n) : s; }
  function lower(el) { return el && el.nodeType === 1 ? I.lower(I.String(I.localName(el))) : ''; }
  function styleOf(el) {
    var v = el.ownerDocument && el.ownerDocument.defaultView;
    return v ? v.getComputedStyle(el) : null;
  }
  // Parent across shadow boundaries.
  function parentOf(n) {
    var p = n.parentNode;
    if (p && p.nodeType === 11 && p.host) return p.host;
    return p && p.nodeType === 1 ? p : null;
  }
  function composedContains(outer, inner) {
    for (var n = inner; n; n = parentOf(n)) if (n === outer) return true;
    return false;
  }
  function deepHit(doc, x, y) {
    var hit = I.docFromPoint(doc, x, y);
    for (var i = 0; hit && hit.shadowRoot && i < 20; i++) {
      var inner = hit.shadowRoot.elementFromPoint(x, y);
      if (!inner || inner === hit) break;
      hit = inner;
    }
    return hit;
  }
  function intersect(a, b) {
    var l = I.max(a.l, b.l), t = I.max(a.t, b.t), r = I.min(a.r, b.r), bt = I.min(a.b, b.b);
    return r > l && bt > t ? { l: l, t: t, r: r, b: bt } : null;
  }
  function viewport() { return { l: 0, t: 0, r: W.innerWidth, b: W.innerHeight }; }
  function isFrame(el) { var t = lower(el); return t === 'iframe' || t === 'frame'; }
  function frameDoc(el) {
    var doc = null;
    try { doc = el.contentDocument; } catch (e) { return null; }
    if (doc && doc.documentElement) { watchDoc(doc); return doc; }
    return null;
  }
  // Top-left corner of a frame's content box in its parent document's viewport.
  function frameOrigin(f) {
    var r = I.rect(f), st = styleOf(f);
    return {
      x: r.left + f.clientLeft + (st ? I.parseFloat(st.paddingLeft) || 0 : 0),
      y: r.top + f.clientTop + (st ? I.parseFloat(st.paddingTop) || 0 : 0)
    };
  }
  function hostOf(src, base) {
    try { return new I.URL(src, base || D.baseURI).hostname; } catch (e) { return ''; }
  }

  var TEXT_INPUTS = { text: 1, search: 1, email: 1, url: 1, tel: 1, number: 1, password: 1, date: 1, 'datetime-local': 1, month: 1, time: 1, week: 1 };
  var BUTTON_INPUTS = { button: 1, submit: 1, reset: 1, image: 1 };
  // ARIA roles mapped onto the snapshot's role list.
  var ROLE_MAP = {
    link: 'link', button: 'button', textbox: 'textbox', searchbox: 'searchbox', checkbox: 'checkbox',
    radio: 'radio', combobox: 'select', listbox: 'select', option: 'option', tab: 'tab',
    menuitem: 'menuitem', menuitemcheckbox: 'menuitem', menuitemradio: 'menuitem', 'switch': 'switch',
    slider: 'other', spinbutton: 'other', treeitem: 'other'
  };
  var SKIP_TAGS = { script: 1, style: 1, noscript: 1, template: 1, head: 1, meta: 1, link: 1, title: 1 };

  function inputType(el) {
    if (lower(el) !== 'input') return '';
    return I.lower(I.String(I.inputType(el) || 'text'));
  }
  function isTextField(el) {
    var tag = lower(el);
    if (tag === 'textarea') return true;
    return tag === 'input' && I.hasOwn(TEXT_INPUTS, inputType(el));
  }
  function isPassword(el) {
    if (lower(el) !== 'input') return false;
    if (inputType(el) === 'password' || hasToken(el, PASSWORD_AUTOCOMPLETE)) { markPassword(el); return true; }
    return !!(seenPassword && I.weakHas(seenPassword, el));
  }
  function hint(s) {
    s = I.strReplace(cut(I.String(s || ''), 200), /([a-z])([A-Z])/g, '$1 $2');
    return I.strReplace(I.lower(s), /[^a-z0-9㐀-鿿]+/g, ' ');
  }
  function labelsText(el) {
    var out = '';
    try {
      var ls = el.labels;
      for (var i = 0; ls && i < ls.length && i < 4; i++) out += ' ' + plainText(ls[i]);
    } catch (e) { /* not a labelable element */ }
    return collapse(out);
  }
  // Fields whose value is never emitted, only its length: passwords, and text fields, selects and
  // editable regions whose autocomplete, name, id, placeholder or label marks a card number,
  // security code, expiry date or one-time code.
  function labelledBy(el) {
    var ids = attr(el, 'aria-labelledby');
    try { return ids ? textOfIds(el, ids) || '' : ''; } catch (e) { return ''; }
  }
  function isSensitive(el) {
    if (!el || el.nodeType !== 1) return false;
    if (isPassword(el)) return true;
    if (!isTextField(el) && lower(el) !== 'select' && !(el.isContentEditable && editingHost(el) === el)) return false;
    if (hasToken(el, SECRET_AUTOCOMPLETE)) return true;
    var text = hint(attr(el, 'name')) + ' | ' + hint(attr(el, 'id')) + ' | ' + hint(attr(el, 'autocomplete')) + ' | ' +
      hint(attr(el, 'placeholder')) + ' | ' + hint(attr(el, 'aria-label')) + ' | ' + hint(attr(el, 'title')) + ' | ' + hint(labelsText(el)) + ' | ' + hint(labelledBy(el));
    return I.test(SECRET_HINT, text);
  }
  // Field values go through the getters captured at document start: a page that redefines `value`
  // afterwards cannot feed this script something else.
  function fieldText(el) {
    var tag = lower(el);
    return I.String((tag === 'input' ? I.inputValue(el) : tag === 'textarea' ? I.areaValue(el) : el.value) || '');
  }
  // Text of an element without the content of any textarea (that content is a value).
  function plainText(node) {
    if (node.nodeType === 3) return node.nodeValue;
    if (node.nodeType !== 1) return '';
    var tag = lower(node);
    if (tag === 'textarea' || tag === 'script' || tag === 'style') return '';
    var s = '';
    for (var c = node.firstChild; c; c = c.nextSibling) s += plainText(c);
    return s;
  }
  function textOf(el) {
    if (lower(el) === 'textarea') return '';
    if (I.querySelectorAll(el, 'textarea').length) return plainText(el);
    return el.innerText || el.textContent || '';
  }
  function editingHost(el) {
    if (!el || !el.isContentEditable) return null;
    var h = el;
    while (parentOf(h) && parentOf(h).isContentEditable) h = parentOf(h);
    return h;
  }
  function isDisabled(el) {
    try { if (el.matches(':disabled')) return true; } catch (e) { /* no selector support */ }
    return I.lower(attr(el, 'aria-disabled')) === 'true';
  }
  function isEditable(el) {
    if (isTextField(el)) return !isDisabled(el) && !el.readOnly;
    return editingHost(el) === el;
  }
  // type=search, role=searchbox, an Enter key labelled search, or a field inside a search landmark.
  function isSearchField(el) {
    if (inputType(el) === 'search') return true;
    if (I.lower(collapse(attr(el, 'role'))) === 'searchbox') return true;
    if (I.lower(attr(el, 'enterkeyhint')) === 'search' || I.lower(attr(el, 'inputmode')) === 'search') return true;
    for (var p = parentOf(el), n = 0; p && n < 8; p = parentOf(p), n++) {
      if (I.lower(collapse(attr(p, 'role'))) === 'search' || lower(p) === 'search') return true;
    }
    return false;
  }

  // The form that owns an element: its form owner, else a <form> ancestor in the same tree.
  function formOf(el) {
    var tag = lower(el);
    if (tag === 'input' || tag === 'button' || tag === 'select' || tag === 'textarea') {
      var f = el.form;
      if (f && f.nodeType === 1 && lower(f) === 'form') return f;
    }
    for (var p = el.parentNode; p && p.nodeType === 1; p = p.parentNode) if (lower(p) === 'form') return p;
    return null;
  }
  function isSubmit(el) {
    var tag = lower(el);
    if (tag === 'input') { var t = inputType(el); return t === 'submit' || t === 'image'; }
    if (tag !== 'button') return false;
    var type = I.lower(collapse(attr(el, 'type')));
    if (type === 'submit') return true;
    if (type === 'button' || type === 'reset') return false;
    return !!formOf(el);
  }

  // Snapshot role of an element, or null when it is not interactive.
  function classify(el, st) {
    var tag = lower(el);
    var explicit = I.lower(I.strSplit(collapse(attr(el, 'role')), ' ')[0] || '');
    var role = explicit && I.hasOwn(ROLE_MAP, explicit) ? ROLE_MAP[explicit] : null;
    if (!role) {
      if (tag === 'a' && I.hasAttribute(el, 'href')) role = 'link';
      else if (tag === 'button' || tag === 'summary') role = 'button';
      else if (tag === 'input') {
        var t = inputType(el);
        if (t === 'hidden') return null;
        if (t === 'checkbox' || t === 'radio') role = t;
        else if (I.hasOwn(BUTTON_INPUTS, t)) role = 'button';
        else if (I.hasOwn(TEXT_INPUTS, t)) role = 'textbox';
        else role = 'other';
      } else if (tag === 'textarea') role = 'textbox';
      else if (tag === 'select') role = 'select';
      else if (el.isContentEditable && editingHost(el) === el) role = 'textbox';
      else if (I.hasAttribute(el, 'onclick') || (I.hasAttribute(el, 'tabindex') && el.tabIndex >= 0)) role = 'button';
      else if (st.cursor === 'pointer') {
        var p = parentOf(el), ps = p ? styleOf(p) : null;
        if (!(ps && ps.cursor === 'pointer')) role = 'button';
      }
    }
    if (role === 'textbox' && isSearchField(el)) role = 'searchbox';
    return role;
  }

  function textOfIds(el, ids) {
    var root = el.getRootNode ? el.getRootNode() : el.ownerDocument;
    var out = [];
    var list = I.strSplit(collapse(ids), ' ');
    for (var i = 0; i < list.length && i < 8; i++) {
      var t = root.getElementById ? root.getElementById(list[i]) : el.ownerDocument.getElementById(list[i]);
      if (t && t.nodeType === 1) I.push(out, collapse(textOf(t)));
    }
    return collapse(I.join(out, ' '));
  }
  // Accessible name. Text fields and selects never use their own text: that is their value.
  function labelOf(el, role) {
    var v;
    if ((v = attr(el, 'aria-labelledby')) && (v = textOfIds(el, v))) return v;
    if ((v = collapse(attr(el, 'aria-label')))) return v;
    if ((v = labelsText(el))) return v;
    if ((v = collapse(attr(el, 'alt')))) return v;
    if ((v = collapse(attr(el, 'title')))) return v;
    if ((v = collapse(attr(el, 'placeholder')))) return v;
    if (role === 'textbox' || role === 'searchbox' || role === 'select' || isTextField(el)) return '';
    if (lower(el) === 'input') return I.hasOwn(BUTTON_INPUTS, inputType(el)) ? collapse(I.inputValue(el)) : '';
    if ((v = collapse(textOf(el)))) return v;
    var img = el.querySelector ? el.querySelector('img[alt], svg[aria-label]') : null;
    return img ? collapse(attr(img, 'alt') || attr(img, 'aria-label')) : '';
  }
  function ariaFlag(el, name) {
    var v = I.lower(attr(el, name));
    return v === 'true' ? true : v === 'false' ? false : null;
  }

  // ---------- snapshot ----------

  function scrollInfo() {
    var doc = D.scrollingElement || D.documentElement;
    var max = doc ? I.max(0, I.round(doc.scrollHeight - W.innerHeight)) : 0;
    return { y: I.max(0, I.round(W.scrollY || 0)), max: max };
  }

  function tree() {
    var table = [];
    var items = [];
    var state = { trunc: false, visited: 0, forms: [], table: table };
    var top = { dx: 0, dy: 0, clip: viewport(), frames: [], transparent: false };
    if (D.body) visitChildren(D.body, top, items, state);
    var id = 's' + (++snapSeq);
    keep(id, table);
    return {
      snapshot: id,
      url: I.String(W.location.href),
      title: cut(collapse(D.title), TITLE_CHARS),
      viewport: { w: I.round(W.innerWidth), h: I.round(W.innerHeight) },
      scroll: scrollInfo(),
      truncated: state.trunc,
      items: items
    };
  }

  function visitChildren(el, ctx, out, state) {
    if (el.shadowRoot) {
      for (var s = el.shadowRoot.firstElementChild; s; s = s.nextElementSibling) visit(s, ctx, out, state);
    }
    for (var c = el.firstElementChild; c; c = c.nextElementSibling) visit(c, ctx, out, state);
  }

  function visibleRect(el, ctx) {
    var r = I.rect(el);
    if (r.width <= 0 || r.height <= 0) return null;
    return intersect({ l: r.left + ctx.dx, t: r.top + ctx.dy, r: r.right + ctx.dx, b: r.bottom + ctx.dy }, ctx.clip);
  }

  // What is hit at a top-level viewport point, checked through every enclosing frame: `ok` when the
  // point reaches `el` (or something inside or around it), else `by` is what is in the way.
  function probe(el, frames, x, y) {
    var px = x, py = y;
    for (var i = 0; i < frames.length; i++) {
      var f = frames[i];
      var over = deepHit(f.ownerDocument, px, py);
      if (over !== f) return { ok: false, by: over };
      var o = frameOrigin(f);
      px -= o.x; py -= o.y;
    }
    var hit = deepHit(el.ownerDocument, px, py);
    return { ok: !!hit && (composedContains(el, hit) || composedContains(hit, el) || labelOver(hit, el)), by: hit };
  }
  // A label laid over its own control (a styled placeholder) passes the tap on to it.
  function labelOver(hit, el) {
    for (var n = hit, i = 0; n && i < 8; n = parentOf(n), i++) {
      if (lower(n) === 'label') { try { return n.control === el; } catch (e) { return false; } }
    }
    return false;
  }

  function formNumber(state, form) {
    for (var i = 0; i < state.forms.length; i++) if (state.forms[i] === form) return i + 1;
    if (state.forms.length >= MAX_FORMS) return null;
    I.push(state.forms, form);
    return state.forms.length;
  }

  function emit(out, state, el, ctx, rect, role) {
    if (out.length >= MAX_ITEMS) { state.trunc = true; return false; }
    var item = {
      i: out.length + 1, role: role, name: cut(labelOf(el, role), NAME_CHARS),
      x: I.round(rect.l), y: I.round(rect.t),
      w: I.round(rect.r - rect.l), h: I.round(rect.b - rect.t)
    };
    var v;
    if (role === 'frame') {
      item.name = cut(hostOf(el.src || attr(el, 'src'), el.ownerDocument.baseURI), NAME_CHARS);
      item.cross_origin = true;
    } else {
      if (isTextField(el)) {
        if (isSensitive(el)) { item.sensitive = true; item.length = fieldText(el).length; }
        else if ((v = fieldText(el))) item.value = cut(v, VALUE_CHARS);
      } else if (lower(el) === 'select') {
        var o = el.options && el.options[el.selectedIndex];
        if (isSensitive(el)) { item.sensitive = true; item.length = 0; }
        else if (o && (v = collapse(o.text))) item.value = cut(v, VALUE_CHARS);
      } else if ((role === 'textbox' || role === 'searchbox') && el.isContentEditable) {
        if (isSensitive(el)) { item.sensitive = true; item.length = I.String(el.innerText || '').length; }
        else if ((v = collapse(el.innerText))) item.value = cut(v, VALUE_CHARS);
      }
      if (lower(el) === 'a') {
        var href = I.String(I.anchorHref(el) || '');
        if (href && !I.test(/^javascript:/i, href)) item.href = cut(href, HREF_CHARS);
      }
      var native = inputType(el);
      if (native === 'checkbox' || native === 'radio') item.checked = !!el.checked;
      else if ((role === 'checkbox' || role === 'radio' || role === 'switch') && (v = ariaFlag(el, 'aria-checked')) !== null) item.checked = v;
      if ((v = ariaFlag(el, 'aria-selected')) !== null) item.selected = v;
      if ((v = ariaFlag(el, 'aria-expanded')) !== null) item.expanded = v;
      if (isDisabled(el)) item.disabled = true;
      if (isSubmit(el)) item.submit = true;
      var form = formOf(el);
      if (form) {
        item.in_form = true;
        var n = formNumber(state, form);
        if (n) item.form = n;
      }
    }
    I.push(out, item);
    var frames = [];
    for (var k = 0; k < ctx.frames.length; k++) I.push(frames, weak(ctx.frames[k]));
    I.push(state.table, { el: weak(el), frames: frames });
    return true;
  }

  function visit(el, ctx, out, state) {
    if (state.trunc) return;
    // Huge pages: the number of visited nodes is bounded too, so a snapshot cannot stall the page.
    if (++state.visited > MAX_VISITED) { state.trunc = true; return; }
    var tag = lower(el);
    if (I.hasOwn(SKIP_TAGS, tag)) return;
    var st = styleOf(el);
    if (!st || st.display === 'none') return;
    var transparent = ctx.transparent || I.parseFloat(st.opacity) === 0;
    var shown = !transparent && st.visibility === 'visible';

    if (tag === 'iframe' || tag === 'frame') { visitFrame(el, ctx, out, state, shown); return; }

    if (shown) {
      var role = classify(el, st);
      if (role) {
        var rect = visibleRect(el, ctx);
        if (rect && probe(el, ctx.frames, (rect.l + rect.r) / 2, (rect.t + rect.b) / 2).ok) {
          if (!emit(out, state, el, ctx, rect, role)) return;
        }
      }
    }
    var child = transparent === ctx.transparent ? ctx
      : { dx: ctx.dx, dy: ctx.dy, clip: ctx.clip, frames: ctx.frames, transparent: transparent };
    visitChildren(el, child, out, state);
  }

  function visitFrame(el, ctx, out, state, shown) {
    var rect = shown ? visibleRect(el, ctx) : null;
    if (!rect) return;
    var doc = ctx.frames.length < MAX_FRAME_DEPTH ? frameDoc(el) : null;
    if (doc) {
      var o = frameOrigin(el);
      var inner = { dx: ctx.dx + o.x, dy: ctx.dy + o.y, clip: rect, frames: ctx.frames.concat([el]), transparent: false };
      if (doc.body) visitChildren(doc.body, inner, out, state);
      return;
    }
    // A cross-origin frame cannot be read: only its presence is listed.
    if (probe(el, ctx.frames, (rect.l + rect.r) / 2, (rect.t + rect.b) / 2).ok) emit(out, state, el, ctx, rect, 'frame');
  }

  // ---------- elements by snapshot id and index ----------

  // { status } when the entry cannot be used, else { el, frames }.
  function entry(snapshot, index) {
    var key = I.String(snapshot);
    if (!I.hasOwn(snaps, key)) return { status: 'expired' };
    var e = typeof index === 'number' ? snaps[key][index - 1] : null;
    if (!e) return { status: 'gone' };
    var el = e.el.deref();
    if (!el || !el.isConnected) return { status: 'gone' };
    var frames = [];
    for (var i = 0; i < e.frames.length; i++) {
      var f = e.frames[i].deref();
      if (!f || !f.isConnected) return { status: 'gone' };
      I.push(frames, f);
    }
    // An element of a frame that has since navigated belongs to a discarded document.
    if (frames.length && (!el.ownerDocument || !el.ownerDocument.defaultView)) return { status: 'gone' };
    return { el: el, frames: frames };
  }
  function topRect(e) {
    var dx = 0, dy = 0;
    for (var i = 0; i < e.frames.length; i++) { var o = frameOrigin(e.frames[i]); dx += o.x; dy += o.y; }
    var r = I.rect(e.el);
    if (r.width <= 0 && r.height <= 0) return null;
    var full = { l: r.left + dx, t: r.top + dy, r: r.right + dx, b: r.bottom + dy };
    // Inside frames only the part showing through every frame counts.
    var clip = viewport(), px = 0, py = 0;
    for (var j = 0; j < e.frames.length && clip; j++) {
      var fr = I.rect(e.frames[j]);
      clip = intersect(clip, { l: fr.left + px, t: fr.top + py, r: fr.right + px, b: fr.bottom + py });
      var fo = frameOrigin(e.frames[j]);
      px += fo.x; py += fo.y;
    }
    return { full: full, visible: clip ? intersect(full, clip) : null };
  }

  function answer(status, el, x, y) {
    return {
      status: status, x: I.round(x || 0), y: I.round(y || 0),
      sensitive: isSensitive(el), editable: !!el && isEditable(el), submit: !!el && isSubmit(el)
    };
  }

  function resolve(snapshot, index) {
    var e = entry(snapshot, index);
    if (e.status) return answer(e.status, null, 0, 0);
    var t = topRect(e);
    if (!t) return answer('gone', e.el, 0, 0);
    if (!t.visible) return answer('offscreen', e.el, (t.full.l + t.full.r) / 2, (t.full.t + t.full.b) / 2);
    var x = (t.visible.l + t.visible.r) / 2, y = (t.visible.t + t.visible.b) / 2;
    return answer(probe(e.el, e.frames, x, y).ok ? 'hit' : 'obscured', e.el, x, y);
  }

  function scrollIntoView(el) {
    try { el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' }); } catch (x) { el.scrollIntoView(); }
  }
  function reveal(snapshot, index) {
    var e = entry(snapshot, index);
    if (e.status) return answer(e.status, null, 0, 0);
    // Outer frames first, so the element's own scroll happens in a frame already on screen.
    for (var i = 0; i < e.frames.length; i++) scrollIntoView(e.frames[i]);
    scrollIntoView(e.el);
    return resolve(snapshot, index);
  }

  // The focused element, followed into open shadow roots and same-origin frames.
  function deepActive() {
    var a = D.activeElement;
    for (var i = 0; a && i < 20; i++) {
      if (a.shadowRoot && a.shadowRoot.activeElement) { a = a.shadowRoot.activeElement; continue; }
      if (isFrame(a)) {
        var doc = frameDoc(a);
        if (doc && doc.activeElement && doc.activeElement !== doc.body) { a = doc.activeElement; continue; }
      }
      break;
    }
    return a;
  }
  function focusElement(el) {
    try { I.focus(el, { preventScroll: true }); } catch (e) { try { el.focus(); } catch (x) { /* not focusable */ } }
  }
  function caretToEnd(el) {
    try {
      if (isTextField(el)) { var n = fieldText(el).length; el.setSelectionRange(n, n); return; }
      var host = editingHost(el);
      if (!host) return;
      var doc = host.ownerDocument, sel = doc.defaultView.getSelection(), range = doc.createRange();
      range.selectNodeContents(host);
      range.collapse(false);
      sel.removeAllRanges();
      sel.addRange(range);
    } catch (e) { /* input types without a selection (email, number) */ }
  }
  function isFocused(el) {
    var a = deepActive();
    if (!a) return false;
    if (a === el) return true;
    var host = editingHost(a);
    return !!host && host === el;
  }

  function focus(snapshot, index) {
    var e = entry(snapshot, index);
    if (e.status) return { ok: false, sensitive: false, reason: e.status };
    var sensitive = isSensitive(e.el);
    if (!isEditable(e.el)) return { ok: false, sensitive: sensitive, reason: 'not_editable' };
    if (!isFocused(e.el)) { focusElement(e.el); caretToEnd(e.el); }
    return { ok: isFocused(e.el), sensitive: sensitive };
  }

  function inputEvent(el, type, inputType, data) {
    var init = { bubbles: true, cancelable: type === 'beforeinput', composed: true, inputType: inputType, data: data };
    var ev = I.InputEvent ? new I.InputEvent(type, init) : new I.Event(type, init);
    return I.dispatch(el, ev);
  }
  function setFieldValue(el, text) {
    if (lower(el) === 'textarea') I.setAreaValue(el, text); else I.setInputValue(el, text);
  }
  // Runs an editing command on the focused element. `handled` is true when the page cancelled
  // `beforeinput` (it does the edit itself, so no fallback may add a second one).
  function editCommand(el, command, value) {
    var doc = el.ownerDocument, seen = null;
    function note(ev) { seen = ev; }
    I.addListener(doc, 'beforeinput', note, true);
    var ok = false;
    try { ok = !!I.execCommand(doc, command, false, value); } catch (e) { ok = false; }
    I.removeListener(doc, 'beforeinput', note, true);
    return { ok: ok, handled: !!seen && seen.defaultPrevented };
  }
  function selectionOf(el) {
    var n = fieldText(el).length, s = n, e = n;
    try {
      if (typeof el.selectionStart === 'number') { s = el.selectionStart; e = el.selectionEnd; }
    } catch (x) { /* no selection on this input type */ }
    return { s: I.min(s, e), e: I.max(s, e) };
  }
  // Replaces the selection of a text field through the native value setter, then reports it the way
  // typing would, so frameworks that track the value (controlled inputs) pick the change up.
  function replaceRange(el, start, end, text, inputType) {
    var before = fieldText(el);
    var next = I.strSlice(before, 0, start) + text + I.strSlice(before, end);
    var limit = typeof el.maxLength === 'number' && el.maxLength >= 0 ? el.maxLength : -1;
    if (limit >= 0 && next.length > limit && text) next = cut(next, I.max(limit, before.length));
    if (!inputEvent(el, 'beforeinput', inputType, text || null)) return;
    setFieldValue(el, next);
    try { var c = I.min(start + text.length, fieldText(el).length); el.setSelectionRange(c, c); } catch (x) { /* no selection */ }
    inputEvent(el, 'input', inputType, text || null);
    I.dispatch(el, new I.Event('change', { bubbles: true }));
  }

  function clear(snapshot, index) {
    var e = entry(snapshot, index);
    if (e.status) return { ok: false, reason: e.status };
    var el = e.el;
    if (isSensitive(el) || isSensitive(editingHost(el))) return { ok: false, reason: 'sensitive' };
    if (!isEditable(el)) return { ok: false, reason: 'not_editable' };
    if (!isFocused(el)) focusElement(el);
    if (isTextField(el)) {
      if (!fieldText(el)) return { ok: true };
      try { el.select(); } catch (x) { /* no selection on this input type */ }
      var r = editCommand(el, 'delete');
      if (fieldText(el) && !r.handled) replaceRange(el, 0, fieldText(el).length, '', 'deleteContentBackward');
      return { ok: !fieldText(el) };
    }
    try {
      var doc = el.ownerDocument, sel = doc.defaultView.getSelection(), range = doc.createRange();
      range.selectNodeContents(el);
      sel.removeAllRanges();
      sel.addRange(range);
      var done = editCommand(el, 'delete');
      if (!done.ok && !done.handled && collapse(el.innerText)) {
        range.deleteContents();
        inputEvent(el, 'input', 'deleteContentBackward', null);
      }
    } catch (x) { return { ok: false }; }
    return { ok: !collapse(el.innerText) };
  }

  function value(snapshot, index) {
    var e = entry(snapshot, index);
    if (e.status) return { length: 0, reason: e.status };
    var el = e.el, v;
    if (isTextField(el)) {
      v = fieldText(el);
      return isSensitive(el) ? { length: v.length } : { length: v.length, value: cut(v, FIELD_CHARS) };
    }
    if (lower(el) === 'select') {
      var o = el.options && el.options[el.selectedIndex];
      v = o ? collapse(o.text) : '';
    } else {
      var host = editingHost(el);
      v = host ? I.String(host.innerText || '') : '';
    }
    return isSensitive(el) || isSensitive(editingHost(el)) ? { length: v.length } : { length: v.length, value: cut(v, FIELD_CHARS) };
  }

  // ---------- page text ----------

  var READ_SKIP = { script: 1, style: 1, noscript: 1, template: 1, head: 1, svg: 1, canvas: 1, iframe: 1, frame: 1, object: 1, embed: 1, textarea: 1, select: 1 };
  var CHROME_TAGS = { nav: 1, footer: 1, aside: 1 };
  var CHROME_ROLES = { navigation: 1, contentinfo: 1, complementary: 1 };

  function isChrome(el) {
    return I.hasOwn(CHROME_TAGS, lower(el)) || I.hasOwn(CHROME_ROLES, I.lower(collapse(attr(el, 'role'))));
  }
  // The main landmark when the page has one; otherwise the body without navigation and footers.
  function contentRoot() {
    var main = D.querySelector('main, [role=main]') || D.querySelector('article');
    return main ? { el: main, chrome: false } : { el: D.body || D.documentElement, chrome: true };
  }

  // Text lines of the page. Field values are never part of it: input values are not text nodes and
  // textareas are skipped.
  function pageText(limit) {
    var root = contentRoot();
    var lines = [], line = '', total = 0, nodes = 0;
    if (!root.el) return '';
    function full() { return total >= limit || nodes >= READ_MAX_NODES; }
    function flush() {
      var t = collapse(line);
      line = '';
      if (t && total < limit) { I.push(lines, t); total += t.length + 1; }
    }
    function walk(node) {
      if (full()) return;
      nodes++;
      if (node.nodeType === 3) { line += node.nodeValue; return; }
      if (node.nodeType !== 1) return;
      var tag = lower(node);
      if (I.hasOwn(READ_SKIP, tag)) return;
      if (root.chrome && isChrome(node)) return;
      // What the user typed into a secret editable region is a value, not page text.
      if (node.isContentEditable && isSensitive(node)) return;
      var st = styleOf(node);
      if (!st || st.display === 'none' || st.visibility === 'hidden') return;
      var h = I.exec(/^h([1-6])$/, tag);
      if (h) {
        flush();
        var t = collapse(textOf(node));
        if (t) { line = I.strSlice('######', 0, I.parseInt(h[1], 10)) + ' ' + t; flush(); }
        return;
      }
      if (tag === 'br') { flush(); return; }
      var block = I.indexOf(st.display, 'inline') !== 0 && st.display !== 'contents';
      if (block) flush();
      var kids = node.shadowRoot ? node.shadowRoot.childNodes : node.childNodes;
      if (tag === 'slot' && node.assignedNodes) {
        var assigned = node.assignedNodes({ flatten: true });
        if (assigned.length) kids = assigned;
      }
      for (var i = 0; i < kids.length; i++) walk(kids[i]);
      if (block) flush();
    }
    walk(root.el);
    flush();
    return I.join(lines, '\n');
  }

  function read(maxChars, offset) {
    var max = typeof maxChars === 'number' && maxChars > 0 ? I.min(I.floor(maxChars), READ_MAX_CHARS) : 8000;
    var text = pageText(READ_MAX_CHARS);
    var start = I.max(0, I.min(typeof offset === 'number' && offset > 0 ? I.floor(offset) : 0, text.length));
    var end = I.min(text.length, start + max);
    return { text: I.strSlice(text, start, end), total: text.length, next_offset: end < text.length ? end : null };
  }

  // ---------- change fingerprint and block-page facts ----------

  function mix(h, s) {
    for (var i = 0; i < s.length; i++) h = (h * 31 + I.charCodeAt(s, i)) | 0;
    return h;
  }
  // Cheap fingerprint: address, scroll position, document text and the state of form controls
  // (their lengths and checked flags, never their values).
  function mark() {
    var h = mix(7, I.String(W.location.href));
    h = mix(h, I.round(W.scrollX || 0) + ',' + I.round(W.scrollY || 0));
    var body = D.body || D.documentElement;
    if (body) {
      h = mix(h, cut(I.String(body.textContent || ''), MARK_CHARS));
      var cs = I.docQuerySelectorAll(D, 'input, textarea, select');
      for (var i = 0; i < cs.length && i < MARK_CONTROLS; i++) {
        var c = cs[i], tag = lower(c);
        h = mix(h, tag === 'select' ? 's' + c.selectedIndex : (c.checked ? 'c' : 'u') + fieldText(c).length);
      }
    }
    var a = deepActive();
    h = mix(h, a ? lower(a) + ':' + attr(a, 'name') + ':' + attr(a, 'id') : '-');
    return { url: I.String(W.location.href), mutations: mutations, hash: h };
  }

  // Embedded frames large enough to be a challenge widget (a hidden or badge-sized frame is not a
  // barrier), and the start of the visible text. An entry is the frame's host; a frame whose path
  // starts with /recaptcha/ is reported as `host/recaptcha`, since that provider shares its host.
  function barrier() {
    var frames = [], seen = {};
    function scan(doc, depth) {
      if (!doc || depth > MAX_FRAME_DEPTH) return;
      var fs = doc.querySelectorAll('iframe, frame');
      for (var j = 0; j < fs.length && frames.length < MAX_BARRIER_FRAMES; j++) {
        var f = fs[j], inner = frameDoc(f);
        if (inner) { scan(inner, depth + 1); continue; }
        var st = styleOf(f), r = I.rect(f);
        if (!st || st.display === 'none' || st.visibility !== 'visible') continue;
        var w = I.min(r.right, W.innerWidth) - I.max(r.left, 0);
        if (depth === 0 ? (w < BARRIER_MIN_W || r.height < BARRIER_MIN_H) : (r.width < BARRIER_MIN_W || r.height < BARRIER_MIN_H)) continue;
        var name = '';
        try {
          var u = new I.URL(f.src || attr(f, 'src'), doc.baseURI);
          if (u.protocol !== 'http:' && u.protocol !== 'https:') continue;
          name = I.lower(u.hostname) + (I.test(/^\/recaptcha\//i, u.pathname) ? '/recaptcha' : '');
        } catch (e) { continue; }
        if (name && !I.hasOwn(seen, name)) { seen[name] = 1; I.push(frames, name); }
      }
    }
    scan(D, 0);
    var body = D.body;
    var text = body ? collapse(I.querySelectorAll(body, 'textarea').length ? plainText(body) : (body.innerText || '')) : '';
    return { frames: frames, sample: cut(text, SAMPLE_CHARS) };
  }

  // ---------- synthetic input (hosts without native input injection) ----------

  // The element at a top-level viewport point, followed into same-origin frames and open shadow
  // roots, with the point in that element's own frame.
  function pointTarget(x, y) {
    var doc = D, px = x, py = y;
    for (var depth = 0; depth <= MAX_FRAME_DEPTH; depth++) {
      var hit = deepHit(doc, px, py);
      if (!hit) return null;
      var inner = isFrame(hit) ? frameDoc(hit) : null;
      if (!inner) return { el: hit, x: px, y: py };
      var o = frameOrigin(hit);
      px -= o.x; py -= o.y;
      doc = inner;
    }
    return null;
  }

  // What a pointer press would focus: the nearest focusable ancestor, or null.
  function focusTarget(el) {
    for (var n = el, i = 0; n && i < 50; n = parentOf(n), i++) {
      var tag = lower(n);
      if (tag === 'input' || tag === 'textarea' || tag === 'select' || tag === 'button') return isDisabled(n) || inputType(n) === 'hidden' ? null : n;
      if ((tag === 'a' || tag === 'area') && I.hasAttribute(n, 'href')) return n;
      if (n.isContentEditable) return editingHost(n);
      if (I.hasAttribute(n, 'tabindex') || tag === 'summary' || isFrame(n)) return n;
    }
    return null;
  }
  function disabledControl(el) {
    for (var n = el, i = 0; n && i < 50; n = parentOf(n), i++) {
      var tag = lower(n);
      if (tag === 'button' || tag === 'input' || tag === 'select' || tag === 'textarea') return isDisabled(n);
    }
    return false;
  }

  function dispatchTap(x, y) {
    if (typeof x !== 'number' || typeof y !== 'number') return { ok: false };
    var t = pointTarget(x, y);
    if (!t) return { ok: false };
    var el = t.el, view = el.ownerDocument.defaultView;
    // A disabled control receives no pointer or click events in a real tap either.
    if (disabledControl(el)) return { ok: false, reason: 'disabled' };
    function at(extra) {
      var init = {
        bubbles: true, cancelable: true, composed: true, view: view, detail: 1,
        clientX: t.x, clientY: t.y, screenX: x, screenY: y, button: 0, buttons: 0
      };
      for (var k in extra) if (I.hasOwn(extra, k)) init[k] = extra[k];
      return init;
    }
    function fire(Ctor, type, extra) {
      // An earlier handler may have removed the target; events then go nowhere, as in a real tap.
      try { return I.dispatch(el, new Ctor(type, at(extra))); } catch (e) { return true; }
    }
    function pointer(type, buttons) {
      var extra = { buttons: buttons, pointerId: 1, pointerType: 'touch', isPrimary: true, width: 1, height: 1, pressure: buttons ? 0.5 : 0 };
      return I.PointerEvent ? fire(I.PointerEvent, type, extra) : true;
    }
    // Touch events for pages that listen to nothing else. A page that cancels them handles the tap
    // itself, and (as in a real browser) gets no mouse events or click after that.
    function touch(type) {
      if (!I.Touch || !I.TouchEvent) return true;
      try {
        var point = new I.Touch({ identifier: 1, target: el, clientX: t.x, clientY: t.y, screenX: x, screenY: y, pageX: t.x + view.scrollX, pageY: t.y + view.scrollY, radiusX: 1, radiusY: 1, force: 0.5 });
        var active = type === 'touchstart' ? [point] : [];
        return I.dispatch(el, new I.TouchEvent(type, { bubbles: true, cancelable: true, composed: true, view: view, touches: active, targetTouches: active, changedTouches: [point] }));
      } catch (e) { return true; }
    }
    pointer('pointerdown', 1);
    var touched = touch('touchstart');
    pointer('pointerup', 0);
    touched = touch('touchend') && touched;
    if (!touched) return { ok: true };
    if (fire(I.MouseEvent, 'mousedown', { buttons: 1 })) {
      // Default action of a press: focus moves to the pressed focusable element, or away.
      var target = el.isConnected ? focusTarget(el) : null;
      var active = deepActive();
      if (target) {
        if (target !== active) { focusElement(target); caretToEnd(target); }
      } else if (active && active !== active.ownerDocument.body) {
        try { I.blur(active); } catch (e) { /* not an HTML element */ }
      }
    }
    fire(I.MouseEvent, 'mouseup', {});
    // A synthetic click still runs the element's activation behaviour (links, checkboxes, submit).
    fire(I.MouseEvent, 'click', {});
    return { ok: true };
  }

  function insertInto(el, text) {
    if (isTextField(el)) {
      if (isDisabled(el) || el.readOnly) return false;
      var before = fieldText(el), sel = selectionOf(el);
      var r = editCommand(el, 'insertText', text);
      if (r.handled) return true;
      var after = fieldText(el);
      if (r.ok && (after !== before || !text)) return true;
      // Same text typed over an identical selection leaves the value unchanged but moves the caret.
      if (r.ok && sel.s !== sel.e && selectionOf(el).s === sel.s + text.length && selectionOf(el).e === sel.s + text.length) return true;
      replaceRange(el, sel.s, sel.e, text, 'insertText');
      return true;
    }
    var host = editingHost(el);
    if (!host) return false;
    var done = editCommand(host, 'insertText', text);
    if (done.ok || done.handled) return true;
    try {
      var doc = host.ownerDocument, s = doc.defaultView.getSelection();
      if (!s.rangeCount || !composedContains(host, s.anchorNode)) caretToEnd(host);
      var range = s.getRangeAt(0);
      range.deleteContents();
      var node = doc.createTextNode(text);
      range.insertNode(node);
      range.setStartAfter(node);
      range.collapse(true);
      s.removeAllRanges();
      s.addRange(range);
      inputEvent(host, 'input', 'insertText', text);
      return true;
    } catch (e) { return false; }
  }

  function insertText(text) {
    if (typeof text !== 'string') return { ok: false };
    var el = deepActive();
    if (!el) return { ok: false };
    // Whatever moved the focus, the agent never types into a secret field.
    if (isSensitive(el) || isSensitive(editingHost(el))) return { ok: false, reason: 'sensitive' };
    return { ok: !text || insertInto(el, text) };
  }

  // Leaves no field focused, so the host shows no keyboard and the viewport keeps its size.
  function blur() {
    var el = deepActive();
    if (!el || el === D.body) return { ok: true };
    try { el.blur(); } catch (e) { return { ok: false }; }
    return { ok: true };
  }

  var KEYS = {
    enter: { key: 'Enter', code: 'Enter', keyCode: 13 },
    backspace: { key: 'Backspace', code: 'Backspace', keyCode: 8 },
    tab: { key: 'Tab', code: 'Tab', keyCode: 9 }
  };
  function keyEvent(el, type, k, charCode) {
    var init = {
      bubbles: true, cancelable: true, composed: true, view: el.ownerDocument.defaultView,
      key: k.key, code: k.code, keyCode: charCode || k.keyCode, which: charCode || k.keyCode, charCode: charCode || 0
    };
    try { return I.dispatch(el, new I.KeyboardEvent(type, init)); } catch (e) { return true; }
  }

  // Implicit submission, as a browser does for Enter in a single-line field: activate the form's
  // default button, or submit a form that has none and only one text field.
  function implicitSubmit(el) {
    var form = formOf(el);
    if (!form) return;
    var controls = form.elements, button = null, fields = 0;
    for (var i = 0; i < controls.length; i++) {
      var c = controls[i];
      if (!button && isSubmit(c)) button = c;
      if (lower(c) === 'input' && I.hasOwn(TEXT_INPUTS, inputType(c))) fields++;
    }
    if (!button) {
      var images = I.querySelectorAll(form, 'input[type=image]');
      if (images.length) button = images[0];
    }
    if (button) { if (!isDisabled(button)) I.click(button); return; }
    if (fields > 1) return;
    if (I.requestSubmit) { try { I.requestSubmit(form); return; } catch (e) { /* fall through */ } }
    if (I.dispatch(form, new I.Event('submit', { bubbles: true, cancelable: true }))) I.formSubmit(form);
  }

  function pressEnter(el) {
    if (!keyEvent(el, 'keypress', KEYS.enter, 13)) return;
    var tag = lower(el);
    if (tag === 'textarea') { insertInto(el, '\n'); return; }
    if (tag === 'input') {
      if (!I.hasOwn(BUTTON_INPUTS, inputType(el))) { I.dispatch(el, new I.Event('change', { bubbles: true })); implicitSubmit(el); }
      else if (!isDisabled(el)) I.click(el);
      return;
    }
    var host = editingHost(el);
    if (host) {
      var r = editCommand(host, 'insertParagraph');
      if (!r.ok && !r.handled) insertInto(host, '\n');
      return;
    }
    if (tag === 'button' || tag === 'summary' || (tag === 'a' && I.hasAttribute(el, 'href'))) {
      if (!isDisabled(el)) I.click(el);
    }
  }

  function pressBackspace(el) {
    if (isTextField(el)) {
      if (isDisabled(el) || el.readOnly) return;
      var before = fieldText(el), sel = selectionOf(el);
      if (!before || (sel.s === 0 && sel.e === 0)) return;
      var r = editCommand(el, 'delete');
      if (r.handled || fieldText(el) !== before) return;
      replaceRange(el, sel.s === sel.e ? sel.s - 1 : sel.s, sel.e, '', 'deleteContentBackward');
      return;
    }
    var host = editingHost(el);
    if (host) editCommand(host, 'delete');
  }

  function pressTab(el) {
    var doc = el.ownerDocument;
    var all = I.docQuerySelectorAll(doc, 'a[href], button, input, select, textarea, summary, [tabindex], [contenteditable]');
    var list = [], at = -1;
    for (var i = 0; i < all.length && list.length < 2000; i++) {
      var c = all[i];
      if (c !== el) {
        if (c.tabIndex < 0 || isDisabled(c) || inputType(c) === 'hidden') continue;
        var r = I.rect(c);
        if (r.width <= 0 || r.height <= 0) continue;
      } else at = list.length;
      I.push(list, c);
    }
    if (!list.length) return;
    var next = list[(at + 1) % list.length];
    if (next === el) return;
    focusElement(next);
    if (isTextField(next)) { try { next.select(); } catch (e) { /* no selection on this input type */ } }
  }

  function key(name) {
    var k = typeof name === 'string' && I.hasOwn(KEYS, name) ? KEYS[name] : null;
    if (!k) return { ok: false };
    var el = deepActive() || D.body;
    if (!el) return { ok: false };
    if (keyEvent(el, 'keydown', k, 0) && el.isConnected) {
      if (name === 'enter') pressEnter(el);
      else if (name === 'backspace') pressBackspace(el);
      else pressTab(el);
    }
    // The key is released wherever focus is by then.
    var up = deepActive() || el;
    keyEvent(up.isConnected ? up : el, 'keyup', k, 0);
    return { ok: true };
  }

  function scrolls(el, st, dx, dy) {
    var oy = st.overflowY, ox = st.overflowX;
    if (dy && (oy === 'auto' || oy === 'scroll') && el.scrollHeight > el.clientHeight + 1) {
      if (dy > 0 ? el.scrollTop + el.clientHeight < el.scrollHeight - 1 : el.scrollTop > 0) return true;
    }
    if (dx && (ox === 'auto' || ox === 'scroll') && el.scrollWidth > el.clientWidth + 1) {
      if (dx > 0 ? el.scrollLeft + el.clientWidth < el.scrollWidth - 1 : el.scrollLeft > 0) return true;
    }
    return false;
  }
  function scrollTarget(target, dx, dy) {
    try { target.scrollBy({ left: dx, top: dy, behavior: 'instant' }); } catch (e) { target.scrollBy(dx, dy); }
  }

  // Scrolls the nearest scrollable ancestor of the element at the point that can still move in that
  // direction; frames are tried innermost first, then the top document.
  function scrollBy(x, y, dx, dy) {
    if (typeof x !== 'number' || typeof y !== 'number' || typeof dx !== 'number' || typeof dy !== 'number') return { ok: false };
    var t = pointTarget(x, y);
    var el = t ? t.el : null;
    for (var depth = 0; el && depth <= MAX_FRAME_DEPTH; depth++) {
      var doc = el.ownerDocument, view = doc.defaultView;
      for (var n = el, i = 0; n && i < 200; n = parentOf(n), i++) {
        if (n === doc.body || n === doc.documentElement || n === doc.scrollingElement) break;
        var st = styleOf(n);
        if (st && scrolls(n, st, dx, dy)) {
          var sx = n.scrollLeft, sy = n.scrollTop;
          scrollTarget(n, dx, dy);
          if (n.scrollLeft !== sx || n.scrollTop !== sy) return { ok: true, moved: true };
        }
      }
      if (!view || view === W) break;
      var fx = view.scrollX, fy = view.scrollY;
      scrollTarget(view, dx, dy);
      if (view.scrollX !== fx || view.scrollY !== fy) return { ok: true, moved: true };
      el = view.frameElement;
    }
    var wx = W.scrollX, wy = W.scrollY;
    scrollTarget(W, dx, dy);
    return { ok: true, moved: W.scrollX !== wx || W.scrollY !== wy };
  }

  var api = I.freeze({
    tree: tree,
    resolve: resolve,
    reveal: reveal,
    focus: focus,
    clear: clear,
    value: value,
    read: read,
    mark: mark,
    barrier: barrier,
    dispatchTap: dispatchTap,
    insertText: insertText,
    blur: blur,
    key: key,
    scrollBy: scrollBy
  });
  // The page can see this function but gets nothing from it without the secret; the property can
  // be neither changed nor deleted.
  // With a function name the call, its JSON arguments and its JSON result are all handled here with
  // the entry points captured above, so nothing the page redefined later takes part.
  var LIMIT = 262144;
  function invoke(name, args) {
    try {
      if (typeof name !== 'string' || !I.hasOwn(api, name)) return { k: 'unknown' };
      var list = I.parse(I.String(args));
      var r = I.apply(api[name], null, list);
      var j = I.stringify(r === undefined ? null : r);
      if (typeof j !== 'string') j = 'null';
      return j.length > LIMIT ? { k: 'big' } : { k: 'ok', j: j };
    } catch (e) { return { k: 'error' }; }
  }
  var bridge = I.freeze(function (key, name, args) {
    if (key !== SECRET) return undefined;
    return name === undefined ? api : invoke(name, args);
  });
  I.defineProperty(W, NAME, { value: bridge, enumerable: false, configurable: false, writable: false });
  return true;
})
