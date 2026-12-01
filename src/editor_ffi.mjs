// The code editor (CodeMirror 6).
//
// The draw-function editor is a real CodeMirror 6 instance rather than a plain
// <textarea>, giving us automatic indentation, matching-bracket highlighting,
// bracket auto-closing, and Gleam syntax highlighting. Lustre renders only an
// empty `unsafe_raw_html` mount node (#code-editor) and never re-patches it
// (its inner_html stays ""), so the CodeMirror DOM we inject survives re-renders.
// A re-render can still replace the node, such as when an element is added before
// it or the panel leaves the view and returns, so reattachEditor moves the editor
// into the new one.
//
// CodeMirror is loaded lazily from a CDN the first time the editor opens, so the
// pane is blank for a moment on first load (and the editor needs the network).

let cmView = null; // the live EditorView, or null when no editor is mounted
let cmApi = null; // Decoration helpers, set once CodeMirror has loaded
let cmOnChange = null; // Gleam callback: receives the document text on every edit
let cmModulePromise = null; // cached import of the CodeMirror bundle
let cmObserver = null; // watches the page for a replaced mount node (see reattachEditor)
let pendingErrorLine = 0; // 1-based line to mark, or 0 for none
let appliedErrorLine = 0;

// Lezer highlight-tag → token-name mapping for our hand-written Gleam tokenizer.
// (The grammar itself is small enough that a StreamLanguage tokenizer is simpler
// than pulling in a full Lezer grammar; the heavy lifting — highlighting,
// indentation, bracket matching — is all CodeMirror's.)
function defineGleam(StreamLanguage) {
  const keywords = new Set([
    "fn", "case", "let", "const", "import", "use", "type", "pub", "as", "if",
    "todo", "panic", "assert",
  ]);
  return StreamLanguage.define({
    token(stream) {
      if (stream.eatSpace()) return null;
      if (stream.match(/^\/\/.*/)) return "comment";
      if (stream.match(/^"(?:[^"\\]|\\.)*"?/)) return "string";
      if (stream.match(/^[0-9]+\.[0-9]+/) || stream.match(/^[0-9]+/)) return "number";
      if (stream.match(/^(True|False|Nil|Ok|Error)\b/)) return "atom";
      const word = stream.match(/^[A-Za-z_][A-Za-z0-9_]*/);
      if (word) {
        if (keywords.has(word[0])) return "keyword";
        if (/^[A-Z]/.test(word[0])) return "typeName"; // Point, Path, ...
        return "variableName";
      }
      if (stream.match(/^(\+\.|-\.|\*\.|\/\.|<=\.|>=\.|<\.|>\.|==|!=|->|<-|\|>|=)/))
        return "operator";
      stream.next();
      return null;
    },
    languageData: { commentTokens: { line: "//" } },
  });
}

function loadCodeMirror() {
  if (cmModulePromise) return cmModulePromise;
  const V = "6";
  cmModulePromise = Promise.all([
    import(`https://esm.sh/@codemirror/view@${V}`),
    import(`https://esm.sh/@codemirror/state@${V}`),
    import(`https://esm.sh/@codemirror/commands@${V}`),
    import(`https://esm.sh/@codemirror/language@${V}`),
    import(`https://esm.sh/@codemirror/autocomplete@${V}`),
    import(`https://esm.sh/@lezer/highlight@1`),
  ]).then(([view, state, commands, language, autocomplete, highlight]) => {
    const { tags: t } = highlight;
    const theme = view.EditorView.theme(
      {
        "&": { color: "#243056", backgroundColor: "transparent", height: "100%" },
        ".cm-content": {
          fontFamily: "ui-monospace, 'SF Mono', Menlo, monospace",
          fontSize: "13px",
          padding: "16px 0",
        },
        ".cm-gutters": {
          backgroundColor: "transparent",
          color: "#8aa0c4",
          border: "none",
        },
        ".cm-activeLine": { backgroundColor: "rgba(255, 255, 255, 0.45)" },
        ".cm-activeLineGutter": { backgroundColor: "rgba(255, 255, 255, 0.28)" },
        ".cm-selectionBackground, &.cm-focused .cm-selectionBackground": {
          backgroundColor: "rgba(120, 160, 255, 0.35)",
        },
        "&.cm-focused .cm-matchingBracket": {
          backgroundColor: "rgba(255, 255, 255, 0.7)",
          color: "#243056",
        },
        ".cm-error-line": { backgroundColor: "rgba(244, 140, 170, 0.38)" },
        ".cm-scroller": { overflow: "auto" },
        "&.cm-focused": { outline: "1px solid rgba(255, 255, 255, 0.85)" },
      },
      { dark: false },
    );
    const highlightStyle = language.HighlightStyle.define([
      { tag: t.keyword, color: "#5b4db8" },
      { tag: t.comment, color: "#7d8aa3", fontStyle: "italic" },
      { tag: t.string, color: "#c45b8a" },
      { tag: t.number, color: "#e07a4c" },
      { tag: [t.atom, t.bool], color: "#3d6fd6" },
      { tag: t.typeName, color: "#2a6f9e" },
      { tag: t.variableName, color: "#243056" },
      { tag: t.operator, color: "#6a7cff" },
    ]);
    const gleam = defineGleam(language.StreamLanguage);

    const errorCompartment = new state.Compartment();

    function create(parent, doc, onChange) {
      const updateListener = view.EditorView.updateListener.of((u) => {
        if (u.docChanged) onChange(u.state.doc.toString());
      });
      const startState = state.EditorState.create({
        doc,
        extensions: [
          view.lineNumbers(),
          view.highlightActiveLine(),
          view.highlightActiveLineGutter(),
          commands.history(),
          view.drawSelection(),
          language.indentOnInput(),
          language.indentUnit.of("  "),
          language.bracketMatching(),
          autocomplete.closeBrackets(),
          language.syntaxHighlighting(highlightStyle),
          gleam,
          view.keymap.of([
            ...autocomplete.closeBracketsKeymap,
            ...commands.defaultKeymap,
            ...commands.historyKeymap,
            commands.indentWithTab,
          ]),
          theme,
          view.EditorView.lineWrapping,
          errorCompartment.of(view.EditorView.decorations.of(view.Decoration.none)),
          updateListener,
        ],
      });
      return new view.EditorView({ state: startState, parent });
    }

    return { create, errorCompartment, Decoration: view.Decoration, EditorView: view.EditorView };
  });
  return cmModulePromise;
}

// Resolve once an element with `id` exists, polling on animation frames, or with
// null after `maxFrames` tries (so a closed editor doesn't wait forever).
function waitForElement(id, maxFrames) {
  return new Promise((resolve) => {
    let tries = 0;
    const check = () => {
      const el = document.getElementById(id);
      if (el) return resolve(el);
      if (tries++ >= maxFrames) return resolve(null);
      requestAnimationFrame(check);
    };
    check();
  });
}

// If a re-render removed the live editor along with its mount node, move it into the
// new node, keeping its text and undo history. Removing a focused element leaves the
// focus on the page's body, so give it back to the editor from there.
function reattachEditor() {
  if (!cmView || cmView.dom.isConnected) return;
  const el = document.getElementById("code-editor");
  if (!el) return; // the panel is out of the view for now
  el.replaceChildren(cmView.dom);
  cmView.requestMeasure();
  if (document.activeElement === document.body) cmView.focus();
}

// Paint or clear the error line. Called after each edit, and again once the
// editor finishes loading if an error arrived first.
function applyErrorLine() {
  if (!cmView || !cmApi) return;
  const { Decoration, EditorView, errorCompartment } = cmApi;
  const doc = cmView.state.doc;
  const line = pendingErrorLine;
  let deco = Decoration.none;
  let scrollTo = null;
  if (line >= 1 && line <= doc.lines) {
    const pos = doc.line(line).from;
    deco = Decoration.set([Decoration.line({ class: "cm-error-line" }).range(pos)]);
    if (line !== appliedErrorLine) scrollTo = pos;
  }
  const effects = [errorCompartment.reconfigure(EditorView.decorations.of(deco))];
  if (scrollTo != null) effects.push(EditorView.scrollIntoView(scrollTo, { y: "center" }));
  cmView.dispatch({ effects });
  appliedErrorLine = line;
}

// line is 1-based. 0 clears the highlight.
export function setErrorLine(line) {
  pendingErrorLine = line | 0;
  applyErrorLine();
}

// The handle is rendered with the code column. Pointer capture keeps the drag
// going when the cursor leaves the handle, and the width is reported once the
// pointer is released so the layout stays where the user left it.
export function bindCodeResize(onWidth) {
  const bind = (handle) => {
    if (handle.dataset.bound) return;
    handle.dataset.bound = "1";
    handle.addEventListener("pointerdown", (event) => {
      if (event.button !== 0) return;
      event.preventDefault();
      handle.setPointerCapture(event.pointerId);
      const col = handle.closest(".code-col");
      const startX = event.clientX;
      const startW = col.getBoundingClientRect().width;
      const widthAt = (clientX) => {
        const max = Math.max(320, window.innerWidth - 240);
        return Math.round(Math.min(max, Math.max(280, startW + clientX - startX)));
      };
      const move = (ev) => {
        if (ev.pointerId !== event.pointerId) return;
        col.style.width = widthAt(ev.clientX) + "px";
      };
      const up = (ev) => {
        if (ev.pointerId !== event.pointerId) return;
        handle.removeEventListener("pointermove", move);
        handle.removeEventListener("pointerup", up);
        onWidth(widthAt(ev.clientX));
      };
      handle.addEventListener("pointermove", move);
      handle.addEventListener("pointerup", up);
    });
  };
  const existing = document.querySelector(".code-resize");
  if (existing) {
    bind(existing);
    return;
  }
  const obs = new MutationObserver(() => {
    const handle = document.querySelector(".code-resize");
    if (!handle) return;
    obs.disconnect();
    bind(handle);
  });
  obs.observe(document.body, { childList: true, subtree: true });
}

export function mountEditor(initialText, onChange) {
  // Tear down any editor from a previous drawing first, so mounting is
  // self-contained: switching drawings just calls this again.
  if (cmView) {
    cmView.destroy();
    cmView = null;
  }
  appliedErrorLine = 0;
  cmOnChange = onChange;
  if (!cmObserver) {
    cmObserver = new MutationObserver(reattachEditor);
    cmObserver.observe(document.body, { childList: true, subtree: true });
  }
  // The mount effect can run before Lustre has committed the #code-editor
  // node to the DOM, so wait for it to appear before loading CodeMirror.
  waitForElement("code-editor", 120).then((mount) => {
    if (!mount) return; // editor closed before the node ever appeared
    loadCodeMirror()
      .then((CM) => {
        const el = document.getElementById("code-editor");
        if (!el) return; // editor was closed before CodeMirror finished loading
        el.innerHTML = "";
        cmApi = CM;
        cmView = CM.create(el, initialText, (t) => {
          if (cmOnChange) cmOnChange(t);
        });
        applyErrorLine();
      })
      .catch((e) => console.error("CodeMirror failed to load:", e));
  });
}
