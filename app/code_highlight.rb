# frozen_string_literal: true

module TnextCodeHighlight
  LANGUAGES = {
    "bash" => "bash", "sh" => "bash",
    "cjs" => "javascript", "javascript" => "javascript", "js" => "javascript", "mjs" => "javascript", "jsx" => "javascript",
    "css" => "css", "diff" => "diff", "patch" => "diff",
    "erb" => "markup", "html" => "markup", "markup" => "markup", "svg" => "markup", "xml" => "markup",
    "json" => "json", "jsonl" => "json",
    "rb" => "ruby", "rake" => "ruby", "ruby" => "ruby",
    "ts" => "typescript", "tsx" => "typescript", "typescript" => "typescript",
    "yaml" => "yaml", "yml" => "yaml"
  }.freeze
  BYTE_LIMIT = 64 * 1024

  STYLE = <<~CSS
    .syntax-code {
      --code-value: var(--theme-warning, #ffb86c);
      --code-string: var(--theme-success, #50fa7b);
      --code-name: var(--theme-info, #8be9fd);
      --code-deleted: var(--theme-danger, #ff5555);
    }
    :root[data-appearance="light"] .syntax-code {
      --code-value: #88430e;
      --code-string: #356046;
      --code-name: #235778;
      --code-deleted: #a4343a;
    }
    .syntax-code .token:is(.comment, .prolog, .doctype, .cdata) { color: var(--muted); }
    .syntax-code .token:is(.keyword, .function, .class-name) { color: var(--code-keyword, var(--accent)); }
    .syntax-code .token:is(.number, .boolean, .regex, .important) { color: var(--code-value); }
    .syntax-code .token:is(.string, .attr-value, .inserted) { color: var(--code-string); }
    .syntax-code .token:is(.property, .tag, .attr-name, .constant) { color: var(--code-name); }
    .syntax-code .token.deleted { color: var(--code-deleted); }
  CSS

  SCRIPT = <<~'JS'
    const highlightedCode = new WeakSet();
    let prismLoad;

    function appendCodeTokens(parent, tokens) {
      for (const token of tokens) {
        if (typeof token === "string") {
          parent.append(token);
          continue;
        }
        const span = document.createElement("span");
        span.classList.add("token", token.type);
        if (token.alias) span.classList.add(...[].concat(token.alias));
        appendCodeTokens(span, Array.isArray(token.content) ? token.content : [token.content]);
        parent.append(span);
      }
    }

    async function highlightCode(scope) {
      const blocks = [...scope.querySelectorAll("[data-code-language]")].filter(code => !highlightedCode.has(code));
      if (!blocks.length) return;
      const version = new URL(document.querySelector('script[src^="/ui-helpers.js"]').src).searchParams.get("v");
      prismLoad ||= fetchFeatureScript(version, "prism").catch(() => { prismLoad = null; });
      await prismLoad;
      for (const code of blocks) {
        const grammar = window.Prism?.languages[code.dataset.codeLanguage];
        if (!grammar || !code.isConnected || highlightedCode.has(code)) continue;
        try {
          const fragment = document.createDocumentFragment();
          appendCodeTokens(fragment, window.Prism.tokenize(code.textContent, grammar));
          code.replaceChildren(fragment);
          highlightedCode.add(code);
        } catch {
          // Keep the readable source if tokenization fails.
        }
      }
    }
  JS
end
