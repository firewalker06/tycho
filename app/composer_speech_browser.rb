# frozen_string_literal: true

module TnextComposerSpeechBrowser
  STYLE = <<~CSS
    #task-speech-status:empty { display: none; }
    #task-speech[aria-pressed="true"] { color: var(--accent); background: var(--selected); }
    @media (max-width: 899px) {
      [data-panel-workspace] #task-agent-dock:has(#task-composer:not([hidden]) #task-speech-status:not(:empty)) {
        max-height: min(75dvh, 360px);
        padding-bottom: calc(6px + var(--speech-clipped-bottom, 0px));
      }
      #task-speech-status { overflow-wrap: anywhere; }
    }
  CSS

  SCRIPT = <<~'JS'
    window.mountComposerSpeech = ({ form, input, editor }) => {
      const button = form.querySelector("#task-speech");
      const status = form.querySelector("#task-speech-status");
      const onMac = /Mac|iPhone|iPad|iPod/.test(navigator.platform);
      const shortcut = (onMac ? "Cmd" : "Ctrl") + "+Shift+.";
      const recognitionClass = () => window.SpeechRecognition || window.webkitSpeechRecognition;
      const available = () => window.isSecureContext && typeof recognitionClass() === "function";
      const compact = matchMedia("(max-width: 899px)");
      let enabled = false, session, composing = false, feedback;

      function revealFeedback() {
        const { dock } = feedback;
        if (!compact.matches || !dock.contains(form) || !status.getClientRects().length) {
          dock.style.removeProperty("--speech-clipped-bottom");
          return;
        }
        const viewport = window.visualViewport;
        const viewportTop = viewport?.offsetTop || 0;
        const viewportBottom = viewport ? viewport.offsetTop + viewport.height : innerHeight;
        const dockBounds = dock.getBoundingClientRect();
        const clippedBottom = Math.max(0, Math.ceil(dockBounds.bottom - viewportBottom));
        if (clippedBottom) dock.style.setProperty("--speech-clipped-bottom", clippedBottom + "px");
        else dock.style.removeProperty("--speech-clipped-bottom");
        if (feedback.manual || !form.contains(document.activeElement)) return;

        const dockTop = dockBounds.top + dock.clientTop;
        const top = Math.max(dockTop, viewportTop);
        const bottom = Math.min(dockTop + dock.clientHeight, viewportBottom);
        const below = Math.ceil(status.getBoundingClientRect().bottom - bottom);
        const above = Math.floor(input.getBoundingClientRect().top - top);
        const distance = above < 0 ? above : Math.max(0, Math.min(below, above));
        const current = dock.scrollTop;
        if (distance) dock.scrollTop = current + distance;
        if (dock.scrollTop !== current) feedback.previous ??= current;
        feedback.revealed = dock.scrollTop;
      }

      function watchFeedback() {
        if (feedback) return;
        const dock = form.closest("[data-panel-workspace] #task-agent-dock");
        if (!dock) return;
        const events = new AbortController();
        const state = feedback = { dock, events, frame: 0, revealed: dock.scrollTop };
        const schedule = () => {
          if (state.frame || feedback !== state) return;
          state.frame = requestAnimationFrame(() => {
            state.frame = 0;
            revealFeedback();
          });
        };
        state.observer = new ResizeObserver(schedule);
        state.observer.observe(status);
        state.observer.observe(dock);
        const options = { passive: true, signal: events.signal };
        window.addEventListener("resize", schedule, options);
        window.visualViewport?.addEventListener("resize", schedule, options);
        window.visualViewport?.addEventListener("scroll", schedule, options);
        dock.addEventListener("scroll", () => {
          // Compare effective dock positions after the browser clamps them to the current scroll range.
          const limit = dock.scrollHeight - dock.clientHeight;
          const clamp = offset => Math.max(0, Math.min(offset, limit));
          const offset = clamp(dock.scrollTop);
          if (offset !== clamp(state.revealed)) state.manual = true;
          state.revealed = offset;
        }, options);
      }

      function render(message = "") {
        const label = session ? "Stop speech recognition" : available() ? "Start speech recognition" :
          "Speech recognition unavailable";
        button.setAttribute("aria-label", label + " (" + shortcut + ")");
        button.setAttribute("aria-pressed", String(Boolean(session)));
        button.title = label + " (" + shortcut + ")";
        const activeFeedback = feedback;
        const restore = !message && activeFeedback && !activeFeedback.manual && activeFeedback.previous !== undefined &&
          form.contains(document.activeElement) && activeFeedback.dock.contains(form) &&
          activeFeedback.dock.scrollTop === activeFeedback.revealed;
        status.textContent = message;
        if (message) {
          watchFeedback();
          if (feedback) revealFeedback();
        } else if (activeFeedback) {
          const { dock, previous, events, observer, frame } = activeFeedback;
          feedback = null;
          events.abort();
          observer.disconnect();
          cancelAnimationFrame(frame);
          dock.style.removeProperty("--speech-clipped-bottom");
          if (restore) dock.scrollTop = previous;
        }
      }

      function eligible() {
        if (!enabled || composing || document.hidden || !form.getClientRects().length ||
            form.closest("[hidden], [inert]")) return false;
        const dialogs = [...document.querySelectorAll("dialog[open], [role=dialog][aria-modal=true]")]
          .filter(dialog => dialog.getClientRects().length);
        return dialogs.every(dialog => dialog === editor);
      }

      function preview(state) {
        const text = state.transcript;
        const prefix = state.text.slice(0, state.selection[0]);
        const suffix = state.text.slice(state.selection[1]);
        if (!text) {
          input.value = state.text;
          input.setSelectionRange(...state.selection);
          return;
        }
        const before = prefix + (prefix && !/\s$/.test(prefix) ? " " : "");
        const after = (suffix && !/^\s|^[,.;!?:]/.test(suffix) ? " " : "") + suffix;
        input.value = before + text + after;
        const caret = before.length + text.length;
        input.setSelectionRange(caret, caret);
        if (!suffix) input.scrollTop = input.scrollHeight;
      }

      function finish({ cancel = false, focus = true, message = "", ended = false } = {}) {
        if (!session) return;
        const state = session;
        const focusInComposer = form.contains(document.activeElement);
        session = null;
        clearTimeout(state.timer);
        if (!ended) {
          try { state.recognition.abort(); } catch {}
        }
        if (cancel) {
          input.value = state.text;
          input.setSelectionRange(...state.selection);
          input.scrollTop = state.scroll;
        } else {
          preview(state);
          if (state.transcript) input.dispatchEvent(new Event("input", { bubbles: true }));
        }
        if (focus && focusInComposer && form.getClientRects().length) input.focus({ preventScroll: true });
        render(message);
      }

      function toggle() {
        if (!eligible()) return;
        if (!available()) {
          render("Speech recognition is unavailable here. Use the keyboard instead.");
          return;
        }
        if (session) {
          if (session.timer) return;
          const state = session;
          render("Finishing transcript…");
          state.timer = setTimeout(() => { if (session === state) finish(); }, 1500);
          try { state.recognition.stop(); } catch { finish(); }
          return;
        }

        if (feedback) render();
        let recognition;
        try {
          const Recognition = recognitionClass();
          recognition = new Recognition();
          recognition.continuous = true;
          recognition.interimResults = true;
          recognition.lang = document.documentElement.lang || navigator.language;
          const state = {
            recognition, text: input.value, transcript: "", scroll: input.scrollTop,
            selection: [input.selectionStart, input.selectionEnd, input.selectionDirection],
          };
          session = state;
          recognition.onresult = event => {
            if (session !== state) return;
            const results = Array.from(event.results || []);
            state.transcript = results.map(result => String(result[0]?.transcript || "").trim()).filter(Boolean).join(" ");
            preview(state);
            render(results.some(result => !result.isFinal) && state.transcript ? "Hearing: " + state.transcript : "Listening…");
          };
          recognition.onend = () => { if (session === state) finish({ ended: true }); };
          recognition.onerror = event => {
            if (session !== state) return;
            const message = {
              "not-allowed": "Microphone permission denied. Check browser permissions and try again.",
              "service-not-allowed": "Speech recognition is blocked by the browser.",
              "audio-capture": "No microphone is available.",
              "network": "Speech recognition lost its network service.",
              "no-speech": "No speech was detected.",
            }[event.error] || "Speech recognition stopped unexpectedly.";
            finish({ cancel: true, ended: true, message });
          };
          input.focus({ preventScroll: true });
          recognition.start();
          render("Listening…");
        } catch {
          const message = "Speech recognition could not start. Check browser permissions and try again.";
          if (session) finish({ cancel: true, message });
          else render(message);
        }
      }

      button.setAttribute("aria-keyshortcuts", (onMac ? "Meta" : "Control") + "+Shift+.");
      button.addEventListener("click", toggle);
      input.addEventListener("beforeinput", () => finish({ focus: false }));
      input.addEventListener("compositionstart", () => { composing = true; finish({ cancel: true, focus: false }); });
      input.addEventListener("compositionend", () => { composing = false; });
      document.addEventListener("visibilitychange", () => {
        if (document.hidden) finish({ cancel: true, focus: false });
      });
      document.addEventListener("keydown", event => {
        if (event.defaultPrevented || event.isComposing || event.keyCode === 229 || event.repeat) return;
        if (event.key === "Escape" && session) {
          event.preventDefault();
          finish({ cancel: true });
          return;
        }
        const primary = onMac ? event.metaKey && !event.ctrlKey : event.ctrlKey && !event.metaKey;
        const active = document.activeElement;
        const otherInput = active?.matches("input, textarea, select, [contenteditable]") && active !== input;
        if (!primary || !event.shiftKey || event.altKey || event.code !== "Period" ||
            otherInput || !eligible() || !available()) return;
        event.preventDefault();
        toggle();
      }, true);
      render();

      return {
        finish, draft() { return session; },
        route() {
          composing = false;
          finish({ cancel: true, focus: false });
          render();
        },
        controls(value) {
          enabled = value;
          button.disabled = !value;
          if (!value) finish({ cancel: true, focus: false });
        },
      };
    };
  JS
end
