# frozen_string_literal: true

require_relative "attachment_views"
require_relative "prompt_queue_browser"
require_relative "prompt_outbox_browser"
require_relative "conversation_browser"
require_relative "composer_files_browser"
require_relative "composer_skills_browser"
require_relative "composer_speech_browser"
require_relative "agent_creation_browser"
require_relative "sandbox_view"

module TnextTaskViews
  def self.create_menu
    <<~HTML
      <div id="task-create" hidden>
        <button type="button" aria-label="Create" aria-haspopup="menu" aria-expanded="false" aria-controls="task-create-menu">
          #{TnextUI.icon("M12 5v14 M5 12h14")}#{TnextUI.icon("m6 9 6 6 6-6")}
        </button>
        <div id="task-create-menu" role="menu" aria-label="Create" hidden>
          <button type="button" role="menuitem" tabindex="-1">#{TnextUI.icon("M12 5v14 M5 12h14")}New agent</button>
          <a href="#projects/new" role="menuitem" tabindex="-1">#{TnextUI.icon(TnextUI::FOLDER)}New project</a>
        </div>
      </div>
    HTML
  end

  def self.views
    <<~HTML
      <dialog id="task-dialog" aria-labelledby="task-form-title">
        <form id="task-form" method="dialog" novalidate>
          <div class="task-form-heading">
            <h2 id="task-form-title">New agent</h2>
            <button type="button" id="task-close" aria-label="Close">×</button>
          </div>
          <div class="task-form-body">
            <p class="task-project">Project <strong id="task-project-name"></strong></p>
            <fieldset id="task-fields">
              <legend class="sr-only">Agent details</legend>
              <div class="task-prompt-card">
                <label id="task-prompt-label" for="task-prompt" hidden>Prompt</label>
                <textarea id="task-prompt" name="prompt" aria-label="Prompt" rows="4" required placeholder="Describe what the agent should do…"></textarea>
              </div>
              #{TnextSandboxView.field(nil)}
              <div class="task-options-row">
                <button type="button" id="task-options-button" aria-expanded="false" aria-controls="task-options"><span aria-hidden="true">+</span> Options</button>
                <small id="task-model-label">codex · default</small>
              </div>
              <div id="task-options" hidden>
                <label id="task-project-picker" class="task-project">Project <select name="project_key"></select></label>
                <label>Name (optional)<input name="name" autocomplete="off" placeholder="Let the agent choose a name"></label>
                <p class="task-workspace" hidden><strong>Workspace</strong> <span id="task-workspace-path"></span></p>
                <div id="task-runtime-options">
                  <div class="task-execution-fields">
                    <label>Harness<select name="agent" aria-describedby="task-harness-help"></select></label>
                    <label>Model<select name="model"></select></label>
                    <label id="task-custom-model" hidden>Custom model ID<input autocomplete="off" maxlength="128"></label>
                    <label>Effort<select name="reasoning_effort"></select></label>
                  </div>
                </div>
                <details id="task-advanced" hidden>
                  <summary>Advanced <small id="task-advanced-label"></small></summary>
                  <div class="task-advanced-fields"><div><label>Response style <select name="response_style_mode" aria-describedby="task-style-help"></select></label>
                  <small id="task-style-help">Global uses the response style from Settings.</small></div></div>
                </details>
              </div>
            </fieldset>
            <p id="task-form-status" role="status"></p>
            <p id="task-harness-help" role="status"></p>
            <p id="task-form-error" role="alert"></p>
            <button type="button" id="task-options-retry" hidden>Retry options</button>
          </div>
          <div class="task-form-footer">
            <small>Enter to run · Shift+Enter for a new line</small>
            <div class="task-form-actions">
              <button type="button" id="task-cancel" hidden>Cancel</button>
              <button type="submit" id="task-create-idle" aria-label="Create">Create</button>
              <button type="submit" id="task-create-run" class="task-primary">Create and run</button>
            </div>
          </div>
        </form>
      </dialog>
      <section id="task-full-entry" aria-labelledby="title" hidden></section>
      #{TnextAgentCreationBrowser::VIEW}
      <section id="task-agent-view" aria-labelledby="title" hidden>
        <template id="task-agent-loading">
          <span class="sr-only">Loading agent…</span>
          <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 384 300" width="192" height="150" aria-hidden="true" focusable="false">
            <style>
              .fred-reader { transform-origin: 189px 208px; }
              .fred-reader-lids { transform-origin: 189px 117px; }
              @media (prefers-reduced-motion: no-preference) {
                .fred-reader { animation: fred-reader-breathe 2.4s ease-in-out infinite; }
                .fred-reader-eyes { animation: fred-reader-sweep 1.2s ease-in-out infinite; }
                .fred-reader-lids { animation: fred-reader-blink 2.4s linear infinite; }
                .fred-reader-lines { animation: fred-reader-lines 4.8s linear infinite; }
                .fred-reader-glasses { animation: fred-reader-specs 4.8s ease-in-out infinite; }
              }
              @keyframes fred-reader-breathe { 0%, 100% { transform: none; } 50% { transform: scale(1.008, .985); } }
              @keyframes fred-reader-sweep { 0%, 100% { transform: translate(-13px, 7px); } 72% { transform: translate(13px, 7px); } }
              @keyframes fred-reader-lines { to { transform: translateY(-64px); } }
              @keyframes fred-reader-specs { 0%, 60%, 84%, 100% { transform: none; } 68%, 76% { transform: translateY(5px); } }
              @keyframes fred-reader-blink { 0%, 90%, 98%, 100% { transform: scaleY(1); } 94% { transform: scaleY(.1); } }
            </style>
            <defs>
              <linearGradient id="fred-reader-navy" x1="0" y1="0" x2="0" y2="1">
                <stop stop-color="#122657"/>
                <stop offset="1" stop-color="#0c1735"/>
              </linearGradient>
              <clipPath id="fred-reader-scroll">
                <rect x="128" y="166" width="122" height="62"/>
              </clipPath>
            </defs>
            <g transform="translate(0 52)">
              <g class="fred-reader">
                <path d="M189 51C250 50 273 54 284 72C293 90 296 113 296 135C296 165 290 186 276 198C262 207 235 208 189 208C143 208 116 207 102 198C88 186 82 165 82 135C82 110 86 88 97 70C108 54 130 51 189 51Z" fill="url(#fred-reader-navy)" stroke="#080a18" stroke-width="6"/>
                <path d="M134 63C112 63 95 74 95 97C96 102 99 99 101 95C108 82 118 76 133 67C136 65 136 63 134 63Z" fill="#4a5f9c"/>
                <g transform="translate(0 -12)">
                  <g>
                    <path d="M131 92Q137 86 145 87" fill="none" stroke="#f9e8cc" stroke-width="6" stroke-linecap="round" stroke-linejoin="round"/>
                    <path d="M234 87Q242 87 248 93" fill="none" stroke="#f9e8cc" stroke-width="6" stroke-linecap="round" stroke-linejoin="round"/>
                  </g>
                  <g class="fred-reader-eyes">
                    <g class="fred-reader-lids">
                      <ellipse cx="145" cy="117" rx="9" ry="13" fill="#f9e8cc"/>
                      <ellipse cx="234" cy="117" rx="9" ry="13" fill="#f9e8cc"/>
                    </g>
                  </g>
                  <path d="M164 148Q189 170 214 148" fill="none" stroke="#f9e8cc" stroke-width="7" stroke-linecap="round" stroke-linejoin="round"/>
                  <g class="fred-reader-glasses" fill="#b2d8f5" fill-opacity=".12" stroke="#b2d8f5" stroke-width="5">
                    <circle cx="147" cy="118" r="25"/>
                    <circle cx="232" cy="118" r="25"/>
                    <path d="M172 114Q189 104 207 114" fill="none" stroke-linecap="round"/>
                  </g>
                </g>
              </g>
              <rect x="126" y="164" width="126" height="68" fill="#f9e8cc" stroke="#080a18" stroke-width="5"/>
              <g clip-path="url(#fred-reader-scroll)">
                <g class="fred-reader-lines">
                  <path d="M142 176H234" stroke="#9fb6dc" stroke-width="5" stroke-linecap="round"/>
                  <path d="M142 192H222" stroke="#9fb6dc" stroke-width="5" stroke-linecap="round"/>
                  <path d="M142 208H234" stroke="#9fb6dc" stroke-width="5" stroke-linecap="round"/>
                  <path d="M142 224H196" stroke="#9fb6dc" stroke-width="5" stroke-linecap="round"/>
                  <path d="M142 240H234" stroke="#9fb6dc" stroke-width="5" stroke-linecap="round"/>
                  <path d="M142 256H222" stroke="#9fb6dc" stroke-width="5" stroke-linecap="round"/>
                  <path d="M142 272H234" stroke="#9fb6dc" stroke-width="5" stroke-linecap="round"/>
                  <path d="M142 288H196" stroke="#9fb6dc" stroke-width="5" stroke-linecap="round"/>
                </g>
              </g>
              <rect x="112" y="155" width="154" height="16" rx="8" fill="#5f78ab" stroke="#080a18" stroke-width="5"/>
              <rect x="112" y="225" width="154" height="16" rx="8" fill="#5f78ab" stroke="#080a18" stroke-width="5"/>
              <rect x="97" y="149" width="30" height="28" rx="13" fill="#14265a" stroke="#080a18" stroke-width="5"/>
              <rect x="251" y="149" width="30" height="28" rx="13" fill="#14265a" stroke="#080a18" stroke-width="5"/>
            </g>
          </svg>
        </template>
        <p id="task-agent-status" role="status"></p>
        <p id="task-header-feedback" role="status"></p>
        <button id="task-agent-retry" type="button" hidden>Retry</button>
        <p id="task-attachment-status" role="status"></p>
        <div class="task-result-layout">
          <div id="task-agent-fragment"></div>
          <aside id="task-attachment-preview" aria-label="Attachment preview panel" hidden></aside>
        </div>
        #{TnextFocusViews.shell}
        <div id="task-agent-dock">
          <div class="task-turn-actions">
            <button id="task-start" type="button" hidden>Run saved prompt</button>
            <button id="task-stop" type="button" hidden>Stop</button>
          </div>
          <div id="task-queue-panel">
            <p data-queue-error role="alert"></p>
            <div class="task-queue-actions">
              <button data-queue-retry-action type="button" hidden>Retry queue action</button>
              <button data-queue-discard-action type="button" hidden>Dismiss queue action</button>
            </div>
          </div>
          <div id="task-composer-slot">
            <div id="task-composer-body">
              <form id="task-composer" aria-label="Send an instruction" hidden novalidate>
                <div class="task-composer-input">
                  <textarea id="task-turn-prompt" name="prompt" aria-label="Prompt" rows="3" placeholder="Send a prompt" enterkeyhint="enter"></textarea>
                  <div class="task-composer-field-actions" role="group" aria-label="Prompt field actions">
                    <button id="task-editor-open" type="button" title="Open full-screen editor" aria-expanded="false">
                      <svg class="icon" aria-hidden="true" viewBox="0 0 24 24">
                        <path class="task-editor-diagonal" d="M4 15v5h5m11-11V4h-5M4 20l6-6m10-10-6 6"></path>
                        <path class="task-editor-vertical" d="M12 3v18M8 7l4-4 4 4m-8 10 4 4 4-4"></path>
                      </svg><span class="sr-only">Open full-screen editor</span>
                    </button>
                    <button id="task-speech" type="button" title="Speech" aria-pressed="false" aria-describedby="task-speech-status">
                      <svg class="icon" aria-hidden="true" viewBox="0 0 24 24"><rect x="9" y="2" width="6" height="13" rx="3"></rect><path d="M5 11v2a7 7 0 0 0 14 0v-2m-7 9v2"></path></svg><span class="sr-only">Speech</span>
                    </button>
                  </div>
                </div>
                <section id="task-review-context" aria-label="Pull request context" hidden></section>
                <section id="task-skill-picker" aria-label="Skills picker" class="composer-popover" popover="manual">
                  <p id="task-skill-status" role="status"></p>
                  <div id="task-skill-options" role="listbox" aria-label="Skills"></div>
                </section>
                <section id="task-linked-picker" class="composer-popover agent-linked-actions" popover="auto" aria-label="Linked agents"></section>
                <details id="task-upload-list-group" class="pending-attachments" open hidden>
                  <summary class="pending-attachment-header">
                    <strong>Ready to attach</strong><span id="task-upload-count"></span>
                    <svg class="icon pending-attachments-toggle" aria-hidden="true" viewBox="0 0 24 24"><path d="m6 9 6 6 6-6"></path></svg>
                  </summary>
                  <ul id="task-upload-list" aria-label="Attached files"></ul>
                </details>
                <ul id="task-upload-status" aria-label="Upload status" aria-live="polite"></ul>
                <div class="task-queue-actions" data-action-strip role="group" aria-label="Prompt actions">
                  <input id="task-upload-input" type="file" multiple hidden>
                  <button id="task-upload" type="button" title="Upload file">
                    <svg class="icon" aria-hidden="true" viewBox="0 0 24 24"><path d="M12 16V3m-5 5 5-5 5 5M4 15v5h16v-5"></path></svg><span class="sr-only">Upload file</span>
                  </button>
                  <div id="task-editor-attachments" hidden></div>
                  <template id="task-composer-attachment-icon"><svg class="icon" aria-hidden="true" viewBox="0 0 24 24"><path d="m20 11-8 8a5 5 0 0 1-7-7l9-9a3 3 0 0 1 5 5l-9 9a1.5 1.5 0 0 1-2-2l8-8"></path></svg></template>
                  <button id="task-linked-agents" type="button" title="Show linked agents" aria-label="Show linked agents" aria-expanded="false" aria-controls="task-linked-picker" popovertarget="task-linked-picker" hidden>
                    #{TnextAttachmentViews.icon("link")}<span data-link-count aria-hidden="true"></span>
                  </button>
                  <button id="task-skill-button" type="button" title="Insert skill" aria-expanded="false" aria-controls="task-skill-picker">
                    <svg class="icon" aria-hidden="true" viewBox="0 0 24 24"><rect x="4" y="4" width="16" height="16" rx="2"></rect><path d="m8 16 8-8"></path></svg><span class="sr-only">Insert skill</span>
                  </button>
                  <span id="task-running-indicator" aria-label="Agent running" title="Agent running" hidden>
                    <svg class="icon" aria-hidden="true" viewBox="0 0 24 24"><path d="M22 12a1 1 0 0 1-10 0 1 1 0 0 0-10 0 M7 20.7a1 1 0 1 1 5-8.7 1 1 0 1 0 5-8.6 M7 3.3a1 1 0 1 1 5 8.6 1 1 0 1 0 5 8.6"></path><circle cx="12" cy="12" r="10"></circle></svg>
                  </span>
                  <button id="task-send-prompt" type="submit" aria-live="polite">Send prompt</button>
                </div>
                <p id="task-speech-status" role="status"></p>
                <p id="task-missing-files" class="ui-alert" data-intent="warning" role="status"></p>
                <p id="task-upload-error" class="ui-alert" data-intent="danger" role="alert"></p>
                <div data-file-drop aria-hidden="true" hidden>Drop files to attach</div>
              </form>
              <p id="task-action-error" role="alert"></p>
              <div class="task-queue-actions">
                <button id="task-action-retry" type="button" hidden>Retry action</button>
                <button id="task-action-remove" type="button" hidden>Remove unconfirmed submission</button>
              </div>
            </div>
          </div>
        </div>
        <dialog id="task-editor" aria-label="Full-screen editor">
          <div class="task-editor-layout">
            <button id="task-editor-close" type="button" aria-label="Close full-screen editor">×</button>
          </div>
        </dialog>
        <dialog class="attachment-confirm" aria-labelledby="attachment-confirm-title">
          <form method="dialog">
            <h3 id="attachment-confirm-title"></h3>
            <p>This removes the attachment from the agent. The source file stays on disk.</p>
            <button value="cancel" autofocus>Cancel</button>
            <button value="delete" class="attachment-danger">Delete attachment</button>
          </form>
        </dialog>
        <dialog id="task-editor-preview" aria-label="Attachment preview"></dialog>
      </section>
    HTML
  end

  STYLE = TnextConversationBrowser::STYLE + TnextAgentCreationBrowser::STYLE + <<~CSS
    .task-turn-actions:has(button:not([hidden])) { display: flex; gap: 8px; margin-bottom: 12px; }
    #task-start { min-height: 44px; font-weight: 600; }
    #task-composer { margin-top: 16px; display: grid; gap: 8px; }
    #task-review-context { display: grid; gap: 6px; max-height: 20dvh; overflow: auto; }
    #task-review-context details { border: 1px solid var(--border); border-radius: 8px; padding: 6px; }
    #task-review-context pre { white-space: pre-wrap; overflow-wrap: anywhere; }
    #task-composer textarea { width: 100%; padding: 8px; border: 1px solid var(--border); border-radius: 8px; background: var(--panel); color: var(--ink); font: inherit; }
    .task-composer-input { display: grid; position: relative; min-height: 0; }
    #task-composer .task-composer-input textarea { display: block; min-height: 92px; padding: 10px 54px 10px 12px; resize: none; }
    .task-composer-field-actions { position: absolute; inset: 3px 5px auto auto; display: grid; grid-template-rows: repeat(2, 42px); color: var(--muted); }
    #task-composer > [aria-label="Prompt actions"] { justify-content: flex-start; }
    #task-composer button[type=submit] { margin-left: auto; }
    #task-linked-agents { position: relative; }
    .composer-popover { position: fixed; inset: auto; margin: 0; overflow: auto; overscroll-behavior: contain;
      padding: 8px; border: 1px solid var(--border); border-radius: 8px; background: var(--panel); color: var(--ink);
      box-shadow: 0 12px 28px rgb(0 0 0 / 32%); }
    #task-linked-picker { padding: 10px 12px; border-color: color-mix(in srgb, var(--accent) 46%, var(--border));
      background: color-mix(in srgb, var(--accent) 8%, var(--panel)); }
    #task-linked-agents [data-link-count] { position: absolute; inset: 0 0 auto auto; background: var(--accent); color: var(--canvas);
      border-radius: 9px; min-width: 16px; font-size: 10px; }
    #task-agent-view:has(#task-composer:not([hidden])) [data-conversation-links] { display: none; }
    #task-running-indicator { display: inline-grid; place-items: center; flex: none; width: 34px; height: 34px; margin-left: auto; color: var(--accent); }
    #task-running-indicator .icon { width: 17px; height: 17px; animation: task-running-spin .9s linear infinite; }
    #task-running-indicator:not([hidden]) + #task-send-prompt { margin-left: 0; }
    @keyframes task-running-spin { to { transform: rotate(360deg); } }
    @media (prefers-reduced-motion: reduce) { #task-running-indicator .icon { animation: none; } }
    #task-composer #task-send-prompt { min-height: 44px; font-weight: 600; }
    #task-composer :is(#task-upload, #task-speech, #task-skill-button, #task-linked-agents, #task-editor-open) {
      display: grid; place-items: center; width: 38px; min-width: 38px; min-height: 42px; padding: 0; border-color: transparent; background: transparent;
    }
    #task-composer :is(#task-upload, #task-speech, #task-skill-button, #task-linked-agents, #task-editor-open) .icon { width: 20px; height: 20px; margin: 0; }
    #task-composer :is(#task-editor-open, #task-speech) .icon { width: 18px; height: 18px; }
    #task-speech { grid-row: 2; }
    .task-editor-vertical { display: none; }
    #task-composer #task-upload { color: var(--theme-pink, #ff79c6); }
    [data-appearance="light"] #task-composer #task-upload { color: var(--muted); }
    #task-composer :is(#task-skill-button, #task-linked-agents) { color: var(--accent); }
    #task-composer [aria-label="Prompt actions"] { gap: 8px; }
    #task-composer :is(#task-upload, #task-skill-button, #task-linked-agents) { width: 36px; min-width: 36px; }
    #task-composer #task-editor-attachments { flex: none; width: 36px; --composer-clip: #8be9fd; }
    [data-appearance="light"] #task-composer #task-editor-attachments { --composer-clip: var(--muted); }
    #task-editor-attachments .attachment-collection > summary {
      display: grid; place-items: center; position: relative; width: 36px; min-height: 44px; padding: 0; list-style: none;
      border-color: transparent; background: transparent; color: var(--composer-clip);
    }
    #task-editor-attachments .attachment-collection > summary::-webkit-details-marker { display: none; }
    #task-editor-attachments .icon { width: 20px; height: 20px; margin: 0; }
    #task-editor-attachments .attachment-collection > summary > span {
      position: absolute; inset: -1px 0 auto auto; min-width: 16px; padding-inline: 3px; border-radius: 9px;
      background: var(--composer-clip); color: var(--canvas); font-size: 10px; font-weight: 700; text-align: center;
    }
    #task-action-error:empty, #task-header-feedback:empty, #task-attachment-status:empty, [data-queue-error]:empty { display: none; }
    #task-editor {
      position: fixed; inset: 0 auto auto 0; width: var(--editor-width, 100%); max-width: none;
      height: var(--editor-height, 100dvh); max-height: none; margin: 0; padding: 0; border: 0;
      background: var(--canvas); color: var(--ink);
      transform: translate(var(--editor-left, 0px), var(--editor-top, 0px));
    }
    #task-editor::backdrop { background: var(--canvas); }
    html:has(#task-editor[open]) { overflow: hidden; }
    .task-editor-layout { display: flex; flex-direction: column; height: 100%; padding: max(12px, var(--top)) max(12px, var(--right)) max(12px, var(--bottom)) max(12px, var(--left)); overflow: auto; overscroll-behavior: contain; }
    #task-editor-close { align-self: end; min-width: 44px; font-size: 22px; flex-shrink: 0; }
    #task-editor #task-composer-body, #task-editor #task-composer, #task-composer-slot[data-expanded] #task-composer { flex: 1; display: flex; flex-direction: column; min-height: 0; }
    :is(#task-editor, #task-composer-slot[data-expanded]) textarea { flex: 1; min-height: 48px; font-size: 16px; resize: none; overflow-y: auto; overscroll-behavior: contain; }
    #task-editor #task-composer { margin-top: 8px; }
    #task-editor #task-composer textarea, #task-composer-slot[data-expanded] #task-composer textarea { height: auto; max-height: none; }
    :is(#task-editor, #task-composer-slot[data-expanded]) .task-composer-input { flex: 1; }
    #task-composer > :not(.task-composer-input) { flex-shrink: 0; }
    @media (min-width: 900px) {
      .task-editor-vertical { display: inline; }
      .task-editor-diagonal { display: none; }
      #task-agent-view:not([data-panel-workspace]):has(#task-composer-slot[data-expanded]) > .task-result-layout { display: none; }
      #task-agent-view:not([data-panel-workspace]) #task-composer-slot[data-expanded] #task-composer {
        block-size: max(240px, calc(100dvh - 216px));
      }
      .agent-panel-grid:has(#task-composer-slot[data-expanded]) [data-agent-pane="conversation"] { visibility: hidden; }
      #task-agent-view[data-panel-workspace] [data-agent-dock-slot]:has(#task-composer-slot[data-expanded]) {
        grid-row: 1 / -1; min-height: 0; display: flex;
      }
      #task-agent-view[data-panel-workspace] #task-agent-dock:has(#task-composer-slot[data-expanded]) {
        flex: 1; max-height: none; display: flex; flex-direction: column;
      }
      #task-composer-slot[data-expanded], #task-composer-slot[data-expanded] #task-composer-body {
        flex: 1; min-height: 0; display: flex; flex-direction: column;
      }
    }
    @media (pointer: coarse) { #task-composer textarea { font-size: 16px; } }
    .conversation-disclosure { display: flex; align-items: center; flex-wrap: wrap; gap: 4px 8px; padding: 8px 12px;
      min-height: 40px; cursor: pointer; list-style: none; font-size: 14px; font-weight: 700; }
    .conversation-disclosure::-webkit-details-marker { display: none; }
    .conversation-disclosure::after { content: ""; width: 8px; height: 8px; margin-inline-start: auto;
      border: solid currentColor; border-width: 0 2px 2px 0; transform: translateY(-2px) rotate(45deg); }
    details[open] > .conversation-disclosure::after { transform: translateY(2px) rotate(225deg); }
    .conversation-disclosure:hover { color: var(--accent); }
    .conversation-status { display: flex; align-items: center; gap: 6px; font-size: 13px; font-weight: 400; color: var(--muted); }
    .conversation-status::before { content: ""; flex: none; width: 8px; height: 8px; border-radius: 50%; background: var(--accent); }
    .conversation-status[data-connected="false"]::before { background: transparent; border: 1px solid currentColor; }
    .queue-summary-reason { flex-basis: 100%; order: 1; color: var(--muted); font-size: 13px; font-weight: 400; }
    #task-queue-panel { container-type: inline-size; margin-block: 8px; }
    [data-task-queue] { position: relative; border: 1px solid var(--border); border-radius: 12px; background: var(--panel); font-size: 14px; }
    [data-task-queue] time, [data-queue-count], .queue-reason { color: var(--muted); font-size: 13px; }
    [data-task-queue] button, [data-queue-edit] > summary { min-height: 40px; padding: 6px 12px; font-size: 14px; }
    [data-queue-edit] > summary { width: fit-content; border: 1px solid var(--border); border-radius: 8px; }
    [data-queue-edit] > summary::after { display: none; }
    [data-task-queue] label { display: flex; align-items: center; gap: 6px; min-height: 28px; }
    [data-task-queue] input { margin: 0; accent-color: var(--accent); }
    .task-queue-body p { margin: 4px 16px; }
    .task-queue-list { max-height: min(36dvh, 280px); overflow-y: auto; overscroll-behavior-y: contain;
      list-style: none; margin: 0; padding: 0; scroll-padding-block: 4px; }
    .task-queue-list :focus-visible { outline-offset: -2px; }
    .task-queue-list li { margin: 0; padding: 0; overflow-wrap: anywhere; border-top: 1px solid var(--border); }
    [data-queue-row] > summary { display: grid; grid-template-columns: minmax(2ch, max-content) minmax(0, 1fr) auto;
      align-items: baseline; gap: 10px; padding: 12px 16px; min-height: 46px; font-size: 14px; font-weight: 550; }
    [data-queue-row] > summary:has(small, .queue-lock) { grid-template-columns: minmax(2ch, max-content) minmax(0, 1fr) auto auto; }
    [data-queue-row] > summary:has(small):has(.queue-lock) { grid-template-columns: minmax(2ch, max-content) minmax(0, 1fr) auto auto auto; }
    .queue-lock-icon { color: var(--muted); align-self: center; display: flex; }
    .queue-position { text-align: right; color: var(--muted); }
    .task-queue-prompt { white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
    [data-queue-row][open] > summary { background: color-mix(in srgb, var(--ink) 9%, var(--panel)); }
    [data-queue-row][open] > summary .task-queue-prompt { white-space: pre-wrap; }
    .task-queue-time { color: var(--muted); }
    .task-queue-actions { display: flex; flex-wrap: wrap; gap: 8px; align-items: center; }
    .queue-row-actions { padding: 12px 16px; justify-content: flex-end; }
    .queue-row-actions > button { color: var(--danger, #ff929e); }
    [data-appearance="light"] .queue-row-actions > button { color: var(--danger, #a73747); }
    [data-queue-selection] { display: flex; align-items: center; gap: 4px; justify-content: flex-end; padding: 0 16px 10px; }
    [data-queue-selection] small { margin-right: auto; color: var(--accent); font-size: 13px; font-weight: 700; }
    [data-queue-selection] button:not([hidden]) { display: inline-flex; align-items: center; justify-content: center; gap: 6px;
      border: 0; border-radius: 9px; background: transparent; padding: 0 10px; min-height: 42px; min-width: 42px; -webkit-tap-highlight-color: transparent; color: var(--ink); }
    [data-queue-selection] button:enabled:hover { background: color-mix(in srgb, var(--ink) 9%, transparent); }
    [data-queue-selection] button:is([aria-pressed="true"], [data-queue-operation="resume"]):not(:disabled) { background: var(--accent); color: var(--panel); }
    [data-queue-selection] button[data-queue-operation^="remove"] { color: var(--danger, #df5265); margin-left: 6px; position: relative; }
    [data-queue-selection] button[data-queue-operation^="remove"]::before { content: ""; position: absolute; left: -5px; height: 20px; width: 1px; background: var(--border); }
    [data-queue-entry] { position: relative; }
    [data-queue-entry] > label { display: none; }
    [data-queue-entry] > label input { appearance: none; width: 18px; height: 18px; padding: 0; margin: 0; border: 1.5px solid var(--muted);
      border-radius: 5px; display: grid; place-items: center; cursor: pointer; background: transparent; }
    [data-queue-entry] > label input:checked { background: var(--accent); border-color: var(--accent); }
    [data-queue-entry] > label input:checked::after { content: ""; width: 8px; height: 4px; border: solid var(--panel);
      border-width: 0 0 2px 2px; transform: translateY(-1px) rotate(-45deg); }
    [data-queue-entry] > label input:focus-visible { outline: 2px solid var(--accent); outline-offset: 3px; }
    [data-queue-entry]:has(> label input:checked) { background: color-mix(in srgb, var(--accent) 17%, var(--panel)); }
    [data-queue-entry]:has(> label input:checked) > details[open] > summary { background: transparent; }
    .task-queue-body:has(#queue-tools[aria-pressed=true]) [data-queue-entry] > label { position: absolute; inset: 0 auto auto 0; width: 44px; height: 46px; display: flex; align-items: center; padding-left: 14px;
      cursor: pointer; -webkit-tap-highlight-color: transparent; }
    .task-queue-body:has(#queue-tools[aria-pressed=true]) [data-queue-entry] > details > summary { padding-inline: 44px 22px; column-gap: 16px; -webkit-tap-highlight-color: transparent; }
    @media (forced-colors: active) { [data-queue-entry] > label input { appearance: auto; } }
    #queue-summary::after { order: -1; margin: 0 4px 0 0; }
    @container (min-width: 540px) {
      [data-task-queue][open]:has([data-queue-selection]:not([hidden])) > summary { margin-right: 275px; min-height: 64px; }
      [data-queue-selection] { position: absolute; top: 11px; right: 16px; padding: 0; gap: 6px; }
      [data-queue-selection] small { margin-right: 6px; }
    }
    .task-queue-body:has(#queue-tools[aria-pressed=true]) .queue-position { display: none; }
    .task-queue-body:has(#queue-tools[aria-pressed=true]) [data-queue-row] > summary { grid-template-columns: minmax(0, 1fr) auto; }
    .task-queue-body:has(#queue-tools[aria-pressed=true]) [data-queue-row] > summary:has(.queue-lock) { grid-template-columns: minmax(0, 1fr) auto auto; }
    [data-queue-edit] { min-width: 0; max-width: 100%; }
    [data-queue-edit][open] { flex-basis: 100%; }
    [data-queue-edit-form] { display: grid; gap: 4px; }
    [data-queue-edit] textarea { display: block; width: 100%; max-height: 116px; resize: vertical;
      background: var(--canvas); color: var(--ink); border: 1px solid var(--border); font: inherit; }
    #task-create { position: absolute; right: 12px; top: calc(10px + var(--top, 0px)); z-index: 3; }
    header:has(#task-create:not([hidden])) .header-row { padding-right: 68px; }
    #task-create > button {
      position: relative; display: grid; place-items: center; padding: 0;
      width: 44px; height: 44px; border: 1px solid color-mix(in srgb, var(--accent) 68%, var(--border));
      border-radius: 8px; background: var(--accent); color: #0a0a0a;
    }
    #task-create > button .icon { width: 24px; height: 24px; stroke-width: 2.5; }
    #task-create > button .icon + .icon { position: absolute; right: 2px; bottom: 2px; width: 12px; height: 12px; }
    #task-create > button[aria-expanded="true"] .icon + .icon { transform: rotate(180deg); }
    :root[data-appearance="light"] #task-create > button { border-color: var(--border); background: #88c0d0; color: var(--ink); }
    #task-create-menu {
      position: absolute; right: 0; top: calc(100% + 6px);
      width: min(190px, 76vw); padding: 6px;
      border: 1px solid var(--border); border-radius: 8px;
      background: var(--panel); box-shadow: var(--shadow);
    }
    #task-create-menu [role="menuitem"] {
      display: grid; grid-template-columns: 24px minmax(0, 1fr); column-gap: 10px;
      align-items: center; width: 100%; min-height: 42px; padding: 7px 10px;
      border: 0; border-radius: 6px; background: transparent; color: var(--ink);
      font-size: 15px; font-weight: 700; line-height: 1.15; text-align: left; text-decoration: none;
    }
    #task-create-menu [role="menuitem"]:is(:hover, :focus-visible) {
      background: var(--panel-soft, color-mix(in srgb, var(--panel), var(--muted) 19%));
    }
    #task-create-menu .icon { width: 18px; height: 18px; color: var(--muted); }
    .task-project-action { display: inline-flex; align-items: center; justify-self: start; padding: 0 12px; min-height: 44px; border: 1px solid var(--border); border-radius: 8px; color: var(--accent); }
    #task-dialog { width: min(560px, calc(100vw - 24px)); max-height: calc(100dvh - 24px); padding: 0; border: 0; border-radius: 12px; color: var(--ink); background: var(--panel); box-shadow: var(--shadow); }
    #task-dialog::backdrop { background: rgb(0 0 0 / 75%); }
    #task-form { display: flex; flex-direction: column; max-height: inherit; margin: 0; }
    .task-form-heading, .task-form-footer { display: flex; justify-content: space-between; align-items: center; gap: 8px; padding: 12px 16px; }
    .task-form-heading { padding-top: 16px; }
    .task-form-heading h2 { margin: 0; font-size: 16px; }
    #task-close { width: 44px; padding: 0; font-size: 22px; }
    .task-form-body { min-height: 0; overflow: auto; padding: 0 16px 24px; }
    #task-fields { display: grid; gap: 12px; min-width: 0; padding: 0; margin: 0; border: 0; }
    .task-project { display: flex; align-items: center; gap: 8px; margin: 0 0 12px; color: var(--muted); overflow-wrap: anywhere; }
    .task-project strong { color: var(--ink); }
    #task-fields :is(textarea, input, select) { width: 100%; color: var(--ink); background: color-mix(in srgb, var(--canvas), black 17%); border: 1px solid var(--border); border-radius: 7px; padding: 8px; font: inherit; }
    #task-fields textarea { min-height: 111px; padding: 12px; resize: vertical; }
    #task-fields > label { display: grid; gap: 4px; min-width: 0; color: var(--muted); font-size: 14px; }
    #task-fields > label select { min-height: 44px; font-size: 16px; }
    [data-sandbox-help]:empty { display: none; }
    .task-options-row { display: flex; justify-content: space-between; align-items: center; gap: 8px; overflow-wrap: anywhere; }
    #task-options-button { border-radius: 999px; }
    #task-options, .task-execution-fields { display: grid; gap: 8px; }
    #task-runtime-options { display: grid; gap: 8px; }
    #task-options label { display: grid; gap: 4px; font-size: 12px; color: var(--muted); min-width: 0; }
    #task-options .task-project { grid-template-columns: auto minmax(0, 1fr); gap: 8px; margin: 0; font-size: 14px; }
    #task-options :is(input, select) { min-height: 44px; }
    #task-options .task-project select { min-height: 34px; }
    .task-execution-fields { grid-template-columns: minmax(0, 1fr) minmax(0, 2fr) minmax(0, 1fr); }
    #task-custom-model { grid-column: 1 / -1; }
    #task-agent-status svg { display: block; max-width: 100%; height: auto; margin-inline: auto; }
    #task-form-status:empty, #task-form-error:empty, #task-agent-status:empty { display: none; }
    #task-form-error { color: var(--ink); }
    .task-form-footer { border-top: 1px solid var(--border); }
    .task-form-footer small, .task-options-row small { color: var(--muted); }
    .task-form-actions { display: flex; flex-wrap: wrap; gap: 8px; }
    #task-advanced { min-width: 0; border: 1px solid var(--border); border-radius: 8px; padding: 8px; }
    #task-advanced summary { cursor: pointer; min-height: 36px; padding: 6px 0; }
    .task-workspace { overflow-wrap: anywhere; font-size: 13px; }
    #task-form .task-primary { color: var(--canvas); background: var(--accent); border-color: var(--accent); font-weight: 700; }
    #task-harness-help { font-size: 13px; }
    #task-form button:disabled { opacity: .55; }
    #task-full-entry #task-form { height: auto; gap: 12px; }
    #task-full-entry .task-form-body { padding: 0; overflow: visible; }
    #task-full-entry #task-fields { gap: 12px; }
    .task-prompt-card { display: grid; }
    #task-full-entry .task-prompt-card { gap: 6px; padding: 10px 12px;
      border: 1px solid var(--border); border-radius: 8px; background: var(--panel); }
    #task-full-entry #task-prompt-label { font-size: 13px; font-weight: 700; }
    #task-full-entry #task-prompt { font-size: max(16px, 1em); background: var(--canvas); }
    #task-full-entry .task-options-row { display: block; }
    #task-full-entry #task-options-button { width: 100%; min-height: 78px; padding-inline: 24px;
      border-color: var(--subtle-border); border-radius: 12px; text-align: start; font-weight: 700; }
    #task-full-entry #task-options-button span { display: inline-block; width: 12px; font-size: 0; }
    #task-full-entry #task-options-button span::before { content: "▸"; font-size: 16px; }
    #task-full-entry #task-options-button[aria-expanded="true"] span::before { content: "▾"; }
    #task-full-entry #task-options, #task-full-entry #task-advanced { padding: 12px; border: 1px solid var(--border); border-radius: 8px; background: var(--panel); }
    .task-advanced-fields { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 8px; }
    .task-advanced-fields #task-runtime-options, .task-advanced-fields .task-execution-fields { display: contents; }
    .task-advanced-fields #task-custom-model { order: 1; }
    .task-advanced-fields > div:first-child, .task-advanced-fields .task-execution-fields > label {
      min-width: 0; padding: 10px; border: 1px solid var(--border); border-radius: 8px;
    }
    #task-full-entry #task-advanced-label { margin-inline-start: 6px; color: var(--muted); }
    #task-full-entry .task-workspace { margin: 4px 0; }
    #task-full-entry .task-form-footer { justify-content: end; padding-inline: 0; }
    #task-full-entry .task-form-actions { width: 100%; justify-content: flex-end; }
    #task-full-entry #task-cancel { margin-inline-end: auto; }
    #task-full-entry .task-form-actions button { font-weight: 700; }
    #task-full-entry #task-create-idle::before { content: "+"; margin-right: 6px; }
    #task-agent-view { min-width: 0; overflow-wrap: anywhere; }
    .task-agent-nav { display: flex; flex-wrap: wrap; gap: 8px; margin-bottom: 12px; }
    .task-agent-nav a { display: inline-flex; align-items: center; max-width: 100%; min-height: 42px; padding: 0 10px; color: var(--ink); border: 1px solid var(--border); border-radius: 8px; overflow-wrap: anywhere; }
    #task-agent-project-link { display: block; max-width: min(170px, 50%); overflow: hidden; text-overflow: ellipsis; line-height: 40px; }
    .task-agent-nav a[aria-current="page"] { color: var(--accent); background: var(--selected); text-decoration: none; }
    #task-messages { display: grid; gap: 12px; margin: 0; padding: 0; list-style: none; }
    .task-message { padding: 12px; border: 1px solid var(--subtle-border); border-radius: 8px; background: var(--panel); }
    .task-message time { color: var(--muted); font-size: 12px; }
    #task-agent-view h2 { font-size: 18px; }
    #task-agent-view a[href] { color: var(--accent); }
    .task-metrics { display: grid; grid-template-columns: repeat(auto-fit, minmax(min(140px, 100%), 1fr)); gap: 8px; }
    .task-metrics > div { padding: 8px 10px; border: 1px solid var(--border); border-radius: 8px; background: color-mix(in srgb, var(--panel), var(--border) 25%); }
    .task-metrics dt { color: var(--muted); font-size: 13px; }
    .task-metrics dd { margin: 0; font-weight: 700; }
    .task-markdown p, .task-markdown li { white-space: pre-wrap; }
    .task-markdown pre, .task-table { max-width: 100%; overflow: auto; }
    .task-markdown pre { padding: 10px; border-radius: 6px; background: var(--canvas); }
    .task-markdown td, .task-markdown th { padding: 4px 8px; border: 1px solid var(--border); text-align: start; }
    .task-markdown table { border-collapse: collapse; }
    .task-summary-info, .task-result-notice { color: var(--muted); }
    .task-attachment { display: grid; gap: 4px; padding: 8px 10px; margin: 8px 0; border: 1px solid var(--border); border-radius: 8px; }
    .task-attachment small { color: var(--muted); }
    @media (max-width: 600px) {
      #task-dialog { width: 100%; height: 100dvh; max-width: none; max-height: none; border-radius: 0; }
      #task-form { height: 100%; }
      .task-form-heading { padding-top: max(16px, var(--top, 0px)); }
      .task-form-body { flex: 1; }
      .task-execution-fields, .task-advanced-fields { grid-template-columns: 1fr; }
      #task-options :is(select, input) { font-size: 16px; }
      .task-form-footer { flex-direction: column; align-items: stretch; padding-bottom: max(24px, var(--bottom, 0px)); }
      .task-form-footer small { text-align: center; }
      .task-form-actions { justify-content: flex-end; }
    }
  CSS

  CREATE_MENU_SCRIPT = <<~'JS'
    function mountCreateMenu(openAgent, switcherOpen) {
      const menu = document.getElementById("task-create");
      const trigger = menu.firstElementChild;
      const menuItems = document.getElementById("task-create-menu");
      const newAgent = menuItems.firstElementChild;
      const newProject = menuItems.lastElementChild;
      function menuOpen(open, focus = false) {
        menuItems.hidden = !open;
        trigger.setAttribute("aria-expanded", String(open));
        if (focus) (open ? newAgent : trigger).focus();
      }

      trigger.addEventListener("click", () => menuOpen(menuItems.hidden, menuItems.hidden));
      trigger.addEventListener("keydown", event => {
        if (!["ArrowUp", "ArrowDown"].includes(event.key)) return;
        event.preventDefault();
        event.stopPropagation();
        menuOpen(true);
        (event.key === "ArrowUp" ? newProject : newAgent).focus();
      });
      menu.addEventListener("keydown", event => {
        if (menuItems.hidden) return;
        if (event.key === "Tab") return menuOpen(false);
        if (!["Escape", "Home", "End", "ArrowUp", "ArrowDown"].includes(event.key)) return;
        event.preventDefault();
        if (event.key === "Escape") menuOpen(false, true);
        else if (event.key === "Home") newAgent.focus();
        else if (event.key === "End") newProject.focus();
        else (document.activeElement === newAgent ? newProject : newAgent).focus();
      });
      document.addEventListener("click", event => {
        if (!menu.contains(event.target)) menuOpen(false);
      });
      newAgent.addEventListener("click", () => { menuOpen(false); openAgent(); });
      newProject.addEventListener("click", () => menuOpen(false));
      document.addEventListener("keydown", event => {
        if (event.key !== "c" || event.altKey || event.ctrlKey || event.metaKey || event.defaultPrevented ||
            (menu.hidden && !document.getElementById("project-new-agent")?.getClientRects().length) ||
            document.querySelector("dialog:modal") || switcherOpen() ||
            event.target.closest?.("input, textarea, select, [contenteditable]")) return;
        event.preventDefault();
        menuOpen(false);
        openAgent();
      });

      return {
        show(visible) {
          menu.hidden = !visible;
          if (!visible) menuOpen(false);
        },
        close(restore = false) {
          if (!menuItems.hidden) menuOpen(false, restore && menuItems.contains(document.activeElement));
        }
      };
    }
  JS

  SCRIPT = TnextConversationBrowser::SCRIPT + TnextAgentCreationBrowser::SCRIPT + <<~'JS'
    window.TnextTaskViews = {
      mount({ request, rawRequest, heading, subtitle, projectHref, refreshShell, activityChanged, agentRead, agentChanged }) {
        const byId = id => document.getElementById(id);
        const dialog = byId("task-dialog");
        const fullEntry = byId("task-full-entry");
        const form = byId("task-form");
        const field = name => form.elements.namedItem(name);
        const prompt = field("prompt");
        const project = field("project_key");
        const optionsButton = byId("task-options-button");
        const options = byId("task-options");
        const harness = field("agent");
        const sandbox = field("sandbox_mode");
        const model = field("model");
        const effort = field("reasoning_effort");
        const customModel = byId("task-custom-model");
        const customInput = customModel.querySelector("input");
        const customOption = new Option("Custom ID…");
        const modelId = () => model.selectedOptions[0] === customOption ? customInput.value : model.value;
        const advanced = byId("task-advanced");
        const runtimeOptions = byId("task-runtime-options");
        const workspaceLabel = byId("task-workspace-path");
        const cancel = byId("task-cancel");
        const style = field("response_style_mode");
        const retryOptions = byId("task-options-retry");
        const help = byId("task-harness-help");
        const run = byId("task-create-run");
        const idle = byId("task-create-idle");
        const menu = byId("task-create");
        const trigger = menu.firstElementChild;
        const view = byId("task-agent-view");
        const fragment = byId("task-agent-fragment");
        const focusBoard = window.TnextFocusBrowser.mount({ view, request });
        const panels = window.TnextAgentPanels.mount({ view, fragment, focusBoard });
        const panelPayloads = new Map();
        const agentStatus = byId("task-agent-status");
        const headerActions = byId("task-conversation-actions");
        const headerTrigger = headerActions.querySelector("summary");
        const headerAction = selector => headerActions.querySelector(selector);
        const headerCopy = byId("task-copy-session");
        const headerFeedback = byId("task-header-feedback");
        const retryRead = byId("task-agent-retry");
        const start = byId("task-start");
        const stop = byId("task-stop");
        const composer = byId("task-composer");
        const turnPrompt = composer.elements.namedItem("prompt");
        const send = composer.querySelector('button[type="submit"]');
        const preparingFiles = new Set();
        const draftFiles = new Map();
        const draftFileIds = new WeakMap();
        const checkingDrafts = new Set();
        const draftBackups = new Map();
        const readingDraftBackups = new Map();
        const draftSaveWarning = "The browser could not save the full draft for reload. Keep this page open to keep your draft.";
        let draftExpiryTimer;
        const draftStorage = window.TnextDraftAttachments;
        const currentAgentKey = () => agentRoute(current)?.key;
        const missingFilesStatus = byId("task-missing-files");
        const stagedFiles = window.mountComposerFiles({
          form: composer, input: byId("task-upload-input"), button: byId("task-upload"),
          list: byId("task-upload-list"), group: byId("task-upload-list-group"), count: byId("task-upload-count"),
          error: byId("task-upload-error"),
          currentKey: currentAgentKey, beforeChange: key => {
            if (!expireDraftFiles(key)) return false;
            saveDraft();
            showControls();
            return true;
          }, changed: count => {
            const key = currentAgentKey();
            const previous = draftFiles.get(key);
            const missing = previous?.missing;
            const remaining = Math.max(0, (missing?.count || 0) - count);
            const files = stagedFiles.filesFor(key);
            const id = files.length ? crypto.randomUUID() : null;
            const ids = files.map(file => {
              if (!draftFileIds.has(file)) draftFileIds.set(file, crypto.randomUUID());
              return draftFileIds.get(file);
            });
            const expiresAt = id ? draftStorage.expires() : undefined;
            const state = { id, ids, expiresAt, count: files.length + remaining,
              revision: (previous?.revision || 0) + 1,
              missing: remaining ? { id: missing.id, count: remaining } : null };
            draftFiles.set(key, state);
            if (id) {
              void draftStorage.save(key, files, draftFileFields(state)).then(saved => {
                if (!saved && currentAgentKey() === key && draftFiles.get(key) === state) {
                  stagedFiles.showError("The browser could not save all files for reload. Keep this page open to send them.");
                }
              });
            } else void draftStorage.remove(key, draftFileFields(state));
            changeDraft(false);
          },
        });
        const skills = window.mountComposerSkills({
          form: composer, input: turnPrompt, request, agentKey: currentAgentKey, changed: () => saveDraft(),
        });
        const actionError = byId("task-action-error");
        const retryAction = byId("task-action-retry");
        const removeAction = byId("task-action-remove");
        const editor = byId("task-editor");
        const linkedAgents = byId("task-linked-agents");
        const editorOpen = byId("task-editor-open");
        const speech = window.mountComposerSpeech({ form: composer, input: turnPrompt, editor });
        const editorBody = byId("task-composer-body");
        const editorAttachments = byId("task-editor-attachments");
        const editorSlot = byId("task-composer-slot");
        const panelEditor = matchMedia("(min-width: 900px)");
        const turnKey = key => draftStorage.metadataKey("tycho-next.pending-turn:", key);
        const draftKey = key => draftStorage.metadataKey("tycho-next.prompt-draft:", key);
        const actionPending = new Set();
        const messageRequests = new Map();
        const receiptReads = new Set();
        const outbox = window.TnextPromptOutbox;
        let turnAttempt = null;
        let draftStamp = "";
        let reviewContext = [];
        let focusDraftKey = "";
        const reviewContextPanel = byId("task-review-context");
        let projects = [];
        let scope = "";
        let previousFocus;
        let optionData = null;
        let projectOptions;
        let loadingOptions = false;
        let formGeneration = 0;
        let profile = null;
        let profiles = [];
        let activeOwner = "";
        let activeProject;
        let projectScope = "";
        let fullForm = false;
        let formHash;
        let fullDraft = null;
        let current = "";
        let displayedHash = "";
        let headerActionsHash = "";
        let generation = 0;
        let readFlight;
        let retryTimer;
        let readTimer;
        let scheduledRead = "";
        let acknowledged = "";
        let snapshot = "";
        let inquiryMarkup = "";
        let restoreEditor = false;
        let restoreControls = null;
        let editorKey = "";
        const inquiries = window.mountInquiry({ fragment, request, controls: showControls, refresh: reloadAgent, agentChanged });
        const queue = window.mountPromptQueue({
          target: byId("task-queue-panel"), request, refresh: reloadAgent,
          fallbackFocus: () => [byId("task-stop"), turnPrompt]
            .find(control => !control.disabled && control.getClientRects().length)?.focus()
        });
        const creation = window.TnextAgentCreationBrowser.mount({
          request, heading, subtitle, openDraft: (projectKey, draft) => openForm(projectKey, trigger, Boolean(scopedForm(location.hash)), draft)
        });

        function setOptions(show) {
          options.hidden = !show;
          optionsButton.setAttribute("aria-expanded", String(show));
          optionsButton.firstElementChild.textContent = show ? "−" : "+";
        }

        function showProject() {
          byId("task-project-name").textContent = project.selectedOptions[0]?.textContent || "Project unavailable";
          byId("task-model-label").textContent =
            [harness.value || "codex", modelId().trim() || "default", effort.value].filter(Boolean).join(" · ");
          byId("task-advanced-label").textContent =
            [style.selectedOptions[0]?.textContent, harness.value, modelId().trim(), effort.value].filter(Boolean).join(" · ");
        }

        const formDraftKey = key => "tycho-next.new-agent-draft:" + key;
        const formActive = () => location.hash === formHash && (fullForm ? !fullEntry.hidden : dialog.open);
        const executionFields = ["agent", "model", "reasoning_effort", "response_style_mode", "sandbox_mode"];

        function readFullDraft(key) {
          try { return JSON.parse(localStorage.getItem(formDraftKey(key))); } catch { return null; }
        }

        function saveCreationDraft(changed) {
          if (!fullForm || !formActive()) return;
          fullDraft = { ...fullDraft, name: field("name").value, options: !options.hidden, advanced: advanced.open };
          if (changed === prompt || (optionData && !loadingOptions)) fullDraft.prompt = prompt.value;
          if (optionData && !loadingOptions) {
            for (const key of executionFields) fullDraft[key] = key === "model" ? modelId() : field(key).value;
          }
          try { localStorage.setItem(formDraftKey(projectScope), JSON.stringify(fullDraft)); } catch {}
        }

        function clearFullDraft() {
          fullDraft = null;
          try { localStorage.removeItem(formDraftKey(projectScope)); } catch {}
        }

        function showCreateState() {
          const locked = loadingOptions || !optionData;
          project.disabled = harness.disabled = model.disabled = customInput.disabled = style.disabled = sandbox.disabled = locked;
          if (locked) effort.disabled = true;
          run.disabled = locked || !project.value || !sandbox.value || !profile?.can_run;
          idle.disabled = locked || !project.value || !sandbox.value || !profile;
          byId("task-form-status").textContent = loadingOptions ? "Loading options…" : "";
        }

        function preserveChoice(control, value) {
          if (value && !Array.from(control.options).some(option => option.value === value)) {
            control.add(new Option(value + " · Saved", value));
          }
          control.value = value;
        }

        function renderEfforts(saved) {
          const choices = profile?.model_suggestions.find(item => item.value === modelId().trim())?.effort_options;
          const available = choices?.allowed ?? profile?.reasoning_effort_suggestions ?? [];
          const next = saved ?? choices?.default ?? "";
          effort.replaceChildren(new Option("Default", ""), ...available.map(item => new Option(item, item)));
          preserveChoice(effort, next);
          effort.disabled = !available.length && !next;
        }

        function catalogOption(label, id) {
          return new Option(label && label !== id ? label + " (" + id + ")" : id, id);
        }

        function showProfile(next, savedEffort = effort.value, savedModel) {
          profile = next;
          const models = profile?.model_suggestions || [];
          const id = savedModel ?? modelId();
          const editing = savedModel === undefined && !customModel.hidden && (!id || document.activeElement === customInput);
          model.replaceChildren(new Option("Default", ""), ...models.map(item => catalogOption(item.label, item.value)), customOption);
          model.value = id;
          customModel.hidden = !editing && model.selectedIndex !== -1 && model.selectedOptions[0] !== customOption;
          if (!customModel.hidden) {
            if (!editing) customInput.value = id;
            model.selectedIndex = customOption.index;
          }
          renderEfforts(savedEffort);
          help.textContent = profile ? profile.creation_help || "" : "Choose a supported harness.";
          form.querySelector("[data-sandbox-help]").textContent = profile?.sandbox_help || "";
          showCreateState();
          showProject();
        }

        const executionDefaults = () => activeProject?.creation_defaults?.[fullForm ? "full" : "quick"];

        async function discover(selected, generation) {
          if (!selected) return;
          const prefix = activeOwner ? "/servers/" + activeOwner : "";
          try {
            const data = await request(prefix + "/harnesses/" + encodeURIComponent(selected.name) + "/catalog");
            if (generation === formGeneration && harness.value === selected.name) {
              showProfile({ ...selected, ...data });
            }
          } catch {
            // Keep the options returned by the selected server.
          }
        }

        async function applyProject(draft) {
          const generation = ++formGeneration;
          const selected = projectOptions.get(project.value);
          activeOwner = selected?.server_key || "";
          profiles = optionData.harnesses;
          activeProject = selected;
          if (activeOwner) {
            loadingOptions = true;
            showCreateState();
            try {
              const data = await request("/servers/" + activeOwner + "/quick-agent/options");
              if (generation !== formGeneration) return;
              activeProject = data.projects.find(item => item.key === selected.resource_key);
              if (!activeProject) throw Error("The peer project is unavailable for creation.");
              profiles = data.harnesses;
            } catch (error) {
              if (generation !== formGeneration) return;
              profiles = [];
              byId("task-form-error").textContent = error.message;
              retryOptions.hidden = false;
            }
            loadingOptions = false;
          }

          const activeTemplate = activeProject?.creation_defaults?.template;
          const defaults = executionDefaults();
          if (fullForm) {
            draft = fullDraft;
            const styleOptions = activeProject?.creation_defaults?.response_style_options;
            const choices = (styleOptions?.choices || []).map(([value, label]) => new Option(label, value));
            style.replaceChildren(...choices);
            const previous = draft?.response_style_mode;
            style.value = choices.some(option => option.value === previous) ? previous : styleOptions?.default || "";
            if (draft?.prompt === undefined) prompt.value = activeTemplate?.prompt ?? "";
            workspaceLabel.textContent = activeProject?.path || "";
          }
          sandbox.value = draft?.sandbox_mode || activeTemplate?.sandbox_mode || sandbox.options[0].value;
          harness.replaceChildren(...profiles.map(item => catalogOption(item.label, item.name)));
          const key = draft?.agent || (defaults?.agent ?? (activeOwner ? "" : optionData.fallback_harness));
          preserveChoice(harness, key);
          const selectedProfile = profiles.find(item => item.name === key);
          showProfile(selectedProfile, draft?.reasoning_effort ?? defaults?.reasoning_effort ?? "",
            draft?.model ?? defaults?.model ?? "");
          void discover(selectedProfile, generation);
        }

        async function loadOptions(draft = null) {
          const generation = ++formGeneration;
          optionData = null;
          loadingOptions = true;
          retryOptions.hidden = true;
          showCreateState();
          try {
            const data = await request("/quick-agent/options");
            if (generation !== formGeneration) return;
            optionData = data;
            projectOptions = new Map(data.projects.map(item => [item.key, item]));
            project.replaceChildren(...data.project_order.map(key => {
              const item = projectOptions.get(key);
              return new Option((item.name || key) + " · " + (item.server_name || "Host"), key);
            }));
            project.value = (fullForm ? projectScope : draft?.project_key || projectScope || data.quick_agent.effective_project_key) || "";
            byId("task-form-error").textContent = project.value ? "" : fullForm ? "Project not found." : "Project not found. Choose an active project.";
            if (!project.value) setOptions(true);
            loadingOptions = false;
            void applyProject(draft);
          } catch (error) {
            if (generation !== formGeneration) return;
            byId("task-form-error").textContent = error.message;
            loadingOptions = false;
            retryOptions.hidden = false;
            showCreateState();
            retryOptions.focus();
          }
        }

        function openForm(projectKey, focus, full = false, draft = null) {
          form.reset();
          fullForm = full;
          projectScope = projectKey;
          previousFocus = focus;
          formHash = location.hash;
          fullDraft = full ? draft || readFullDraft(projectKey) : null;
          const values = full ? fullDraft : draft;
          advanced.open = values?.advanced ?? Boolean(full && draft);
          for (const control of [advanced, cancel, byId("task-prompt-label"), workspaceLabel.parentElement]) control.hidden = !full;
          for (const control of [byId("task-project-picker"), byId("task-model-label"), form.querySelector(".task-form-heading"),
              form.querySelector(".task-form-body > .task-project"), form.querySelector(".task-form-footer > small")]) control.hidden = full;
          prompt.rows = full ? 9 : 4;
          prompt.setAttribute("enterkeyhint", full ? "enter" : "send");
          if (full) {
            fullEntry.append(form);
            advanced.querySelector(".task-advanced-fields").append(runtimeOptions);
            fullEntry.hidden = false;
          } else {
            dialog.append(form);
            advanced.before(runtimeOptions);
          }
          project.replaceChildren();
          harness.replaceChildren();
          model.replaceChildren();
          customModel.hidden = true;
          style.replaceChildren();
          help.textContent = "";
          workspaceLabel.textContent = "";
          byId("task-project-name").textContent = projects.find(item => item.key === projectKey)?.name || "";
          byId("task-model-label").textContent = "";
          byId("task-advanced-label").textContent = "";
          setOptions(values?.options ?? Boolean(draft));
          prompt.value = values?.prompt ?? "";
          field("name").value = values?.name ?? "";
          prompt.removeAttribute("aria-invalid");
          byId("task-form-error").textContent = "";
          if (!full && !dialog.open) dialog.showModal();
          void loadOptions(values);
          if (!full) prompt.focus();
        }

        function openQuickAgent() {
          if (creation.resumeLegacy()) return;
          openForm(scope, trigger);
        }

        retryOptions.addEventListener("click", () => void loadOptions(fullForm ? fullDraft : null));
        project.addEventListener("change", () => {
          byId("task-form-error").textContent = "";
          retryOptions.hidden = true;
          void applyProject(null);
        });
        style.addEventListener("change", showProject);
        sandbox.addEventListener("change", showCreateState);
        harness.addEventListener("change", () => {
          const item = profiles.find(item => item.name === harness.value);
          showProfile(item, "", "");
          void discover(item, ++formGeneration);
        });
        model.addEventListener("change", () => {
          customModel.hidden = model.selectedOptions[0] !== customOption;
          if (!customModel.hidden) customInput.value = "";
          renderEfforts();
          showProject();
        });
        customInput.addEventListener("change", () => {
          renderEfforts();
          showProject();
        });
        optionsButton.addEventListener("click", () => {
          setOptions(options.hidden);
          saveCreationDraft();
        });
        advanced.addEventListener("toggle", () => saveCreationDraft());
        form.addEventListener("change", () => saveCreationDraft());
        form.addEventListener("input", event => {
          prompt.removeAttribute("aria-invalid");
          byId("task-form-error").textContent = "";
          showProject();
          saveCreationDraft(event.target);
        });
        byId("task-close").addEventListener("click", () => dialog.close());
        cancel.addEventListener("click", () => {
          clearFullDraft();
          location.hash = "#project/" + segment(projectScope);
        });
        dialog.addEventListener("close", () => {
          if (dialog.open || fullForm) return;
          ++formGeneration;
          if (location.hash === formHash) previousFocus?.focus();
        });
        form.addEventListener("keydown", event => {
          if (fullForm || event.key !== "Enter" || (event.target !== prompt && event.target !== field("name")) ||
              event.shiftKey || event.altKey || event.ctrlKey || event.metaKey || event.isComposing) return;
          event.preventDefault();
          if (!event.repeat && !run.disabled) form.requestSubmit(run);
        });

        form.addEventListener("submit", event => {
          event.preventDefault();
          if (!formActive() || !event.submitter || event.submitter.disabled) return;
          const text = prompt.value;
          const error = byId("task-form-error");
          if (!text.trim()) {
            error.textContent = "Prompt is required.";
            prompt.setAttribute("aria-invalid", "true");
            prompt.focus();
            return;
          }
          if (!project.value) {
            error.textContent = fullForm ? "Project not found." : "Choose an active project.";
            if (!fullForm) {
              setOptions(true);
              project.focus();
            }
            return;
          }
          const payload = {
            project_key: project.value, prompt: text, agent: field("agent").value, quick_agent: !fullForm,
            sandbox_mode: sandbox.value,
            start: event.submitter !== idle, client_request_id: crypto.randomUUID()
          };
          const defaults = executionDefaults();
          if (fullForm) {
            const activeTemplate = activeProject?.creation_defaults?.template;
            if (activeTemplate) {
              payload.template_key = activeTemplate.key;
            }
            payload.response_style_mode = style.value;
          }
          for (const key of ["name", "model", "reasoning_effort"]) {
            const value = (key === "model" ? modelId() : field(key).value).trim();
            if (value || (key !== "name" && defaults?.[key])) payload[key] = value;
          }
          if (fullForm) clearFullDraft();
          else dialog.close();
          creation.begin(payload, formHash || "#agents");
        });

        const segment = key => encodeURIComponent(key);
        const agentHash = key => "#agent/" + segment(key);
        const summaryHash = (key, id) => agentHash(key) + "/summary" + (id ? "/" + segment(id) : "");
        const decode = value => { try { return decodeURIComponent(value); } catch { return ""; } };
        const scopedForm = hash => decode(hash.split("?")[0].match(/^#project\/([^/]+)\/agent\/new\/?$/)?.[1] || "");
        const attachments = window.TnextAttachmentBrowser.mount({
          view, panels, request, rawRequest, routeChanged: hash => { location.hash = hash; }, reload: reloadAttachment
        });
        const conversation = window.TnextConversationBrowser.mount({ fragment, request, readingChanged: scheduleReading });
        const agentRoute = hash => {
          const review = workspaceReviewRoute(hash);
          if (review) return { key: review.key, review: true };
          const attachment = attachments.route(hash);
          if (attachment) return attachment;
          const parts = hash.match(/^#agent\/([^/]+)(\/summary(?:\/([^/]+))?)?$/);
          if (!parts) return null;
          const id = parts[3] || "";
          return { key: decode(parts[1]), summary: Boolean(parts[2]), id: decode(id) || id };
        };

        function route(catalog, { agentHash: agentHashOverride }) {
          const pageHash = location.hash;
          // A project diff can display Conversation at a different URL.
          const hash = agentHashOverride || pageHash;
          const selected = catalog && agentRoute(hash);
          const formProject = catalog && scopedForm(hash);
          const creating = creation.show(catalog);
          projects = catalog || [];
          scope = decode(hash.split("?")[0].match(/^#project\/([^/]+)\/?$/)?.[1] || "");
          if (dialog.open && (hash !== formHash || !catalog)) dialog.close();
          if (!fullEntry.hidden && (hash !== formHash || !catalog)) {
            fullEntry.hidden = true;
            ++formGeneration;
          }
          if (catalog && !dialog.open && fullEntry.hidden && !creation.restoreForm(hash, formProject) && formProject) {
            openForm(formProject, null, true);
          }
          view.hidden = !selected;
          const next = selected ? hash : "";
          const sameAgentRoute = current === next;
          const samePage = displayedHash === pageHash;
          displayedHash = pageHash;
          if (sameAgentRoute && (samePage || !selected)) {
            if (selected) updateHeader();
            return Boolean(selected || formProject) || creating;
          }
          const previous = agentRoute(current);
          const oldKey = previous?.key;
          // The panel click can expose Conversation before its hashchange runs.
          const keepHeaderActions = previous?.summary && oldKey === selected?.key && pageHash === agentHash(oldKey) &&
            headerActions.open && headerActionsHash === pageHash;
          speech.route();
          if (editorKey) closeEditor(false);
          linkedPicker.hidePopover();
          if (oldKey !== selected?.key) linkedPicker.replaceChildren();
          skills.close(false, false);
          restoreControls = null;
          current = next;
          attachments.resetPreview(selected);
          byId("task-attachment-status").textContent = "";
          panels.select(selected, !agentHashOverride && Boolean(selected?.key));
          focusBoard.select(selected?.key || "");
          queue.setKey(selected?.attachment ? "" : selected?.key);
          stagedFiles.resetFeedback();
          if (oldKey !== selected?.key || previous?.attachment && !selected?.attachment) {
            turnAttempt = null;
            let draft;
            try {
              if (selected?.key && !selected.attachment) {
                turnAttempt = JSON.parse(sessionStorage.getItem(turnKey(selected.key)));
                draft = readDraftMetadata(selected.key);
              }
            } catch {}
            showSavedDraft(draft);
            actionError.textContent = turnAttempt ? "Action not confirmed." : "";
            if (selected?.key && !selected.attachment) {
              const key = selected.key;
              if (draftBackups.has(key) || draftFiles.has(key)) startDraftRestore(key, draft);
              else void restoreDraftBackup(key, draftStamp, draft);
            }
          }
          readFlight = null;
          clearTimeout(retryTimer);
          clearTimeout(readTimer);
          readTimer = null;
          const readGeneration = ++generation;
          if (!samePage && !keepHeaderActions && headerActions.open) {
            const focused = document.activeElement;
            // A hidden menu item can still receive the next key before layout updates.
            if (headerActions.contains(focused)) focused.blur();
            headerActions.open = false;
          }
          if (!sameAgentRoute) {
            headerFeedback.textContent = "";
            headerCopy.hidden = true;
            if (!keepHeaderActions) headerActions.hidden = true;
            acknowledged = "";
            snapshot = "";
          }
          if (oldKey !== selected?.key) {
            conversation.reset(selected?.key ? "/ui/fragments/agents/" + segment(selected.key) : null);
          }
          if (!sameAgentRoute && oldKey !== selected?.key) {
            inquiryMarkup = "";
            panelPayloads.clear();
            fragment.replaceChildren();
            attachments.decorate(fragment);
          }
          if (!selected) return Boolean(formProject) || creating;
          if (!sameAgentRoute) {
            showControls();
            showLoading(selected);
          }
          updateHeader();
          void readAgent(selected, readGeneration);
          return true;
        }

        function showSavedDraft(draft) {
          draftStamp = draft?.stamp || crypto.randomUUID();
          reviewContext = Array.isArray(draft?.review_context) ? draft.review_context : [];
          showReviewContext();
          turnPrompt.value = draft?.text ?? turnAttempt?.body?.prompt ?? "";
          turnPrompt.setSelectionRange(draft?.start ?? turnPrompt.value.length, draft?.end ?? turnPrompt.value.length, draft?.direction);
          restoreEditor = Boolean(draft?.open);
          restoreControls = draft ? { skills: draft.skills, focus: draft.focus } : null;
        }

        function startDraftRestore(key, draft) {
          restoreDraft(key, draft, messageAttempt(key) || turnAttempt);
          if (turnAttempt?.action === "messages") {
            const legacy = { ...turnAttempt, draft_stamp: draftStamp, missing_files_id: draftFiles.get(key)?.missing?.id };
            saveDraft(key, restoreEditor);
            void outbox.adopt(key, legacy).then(() => {
              saveTurn(null, key);
              syncOutbox(key);
            }).catch(() => {});
          }
          syncOutbox(key);
          void outbox.hydrate(key).then(() => syncOutbox(key));
        }

        async function readDraftBackup(key, session) {
          const existing = readingDraftBackups.get(key);
          const read = existing || draftStorage.readMetadata(key, session, revision => clearDraftSession(key, session, revision));
          if (!existing) readingDraftBackups.set(key, read);
          const draft = await read;
          if (readingDraftBackups.get(key) === read) {
            readingDraftBackups.delete(key);
            draftBackups.set(key, draft === session ? null : draft);
          }
          return draft;
        }

        async function restoreDraftBackup(key, stamp, session) {
          const draft = await readDraftBackup(key, session);
          const route = agentRoute(current);
          if (route?.key !== key || route.attachment || draftStamp !== stamp) return;
          if (draft !== session) showSavedDraft(draft);
          startDraftRestore(key, draft);
          showControls();
          showRestoredDraftControls(route);
        }

        function restoreDraft(key, saved, pending) {
          if (checkingDrafts.has(key)) return;
          const hadDraftFiles = draftFiles.has(key);
          const state = prepareDraftFiles(key, saved, pending);
          if (!saved?.stamp && !saved?.file_count && !hadDraftFiles) {
            void draftStorage.tab().then(tab => retryDraftCleanups(key, tab));
            return;
          }
          checkingDrafts.add(key);
          let finished = false;
          const ready = () => {
            if (finished) return;
            finished = true;
            checkingDrafts.delete(key);
            if (state?.restoring && draftFiles.get(key) === state) void restoreDraftFiles(key, state);
            if (currentAgentKey() === key) showControls();
          };
          const timeout = setTimeout(ready, 2000);
          void draftStorage.tab().then(async tab => {
            if (!tab) return;
            const local = outbox.localSettlement(key, tab);
            const submission = outbox.draftSubmission(key);
            // The original outcome can be available while an IndexedDB read stalls.
            const immediate = local && (!submission || local.id === submission.id) ? local : null;
            if (immediate) settleDraft(key, immediate, tab);
            const settlement = outbox.settlement(key, tab, submission?.id).then(receipt => {
              if (receipt && receipt.id !== immediate?.id) settleDraft(key, receipt, tab);
            });
            await Promise.all([outbox.restoreSubmission(key, tab), settlement, retryDraftCleanups(key, tab)]);
          }).finally(() => {
            clearTimeout(timeout);
            ready();
          });
        }

        function prepareDraftFiles(key, saved, pending) {
          if (draftFiles.has(key) || !saved) return;
          if (!saved.file_count) {
            if (saved.draft_files_revision) draftFiles.set(key, { revision: saved.draft_files_revision });
            return;
          }
          const id = saved.draft_files_id;
          if (!id && !saved.missing_files_id && (pending?.stored_files || pending?.body?.attachments?.length) &&
              (!pending.draft_stamp || pending.draft_stamp === saved.stamp)) return;
          const state = { id, ids: saved.draft_file_ids, expiresAt: saved.draft_files_expiry,
            revision: saved.draft_files_revision,
            count: saved.file_count, restoring: Boolean(id),
            missing: saved.missing_files_id ? { id: saved.missing_files_id, count: saved.missing_files_count || saved.file_count } : null };
          draftFiles.set(key, state);
          if (!id) state.missing ||= { id: crypto.randomUUID(), count: state.count };
          return state;
        }

        async function restoreDraftFiles(key, state) {
          const tab = await draftStorage.tab();
          const unsubmitted = await draftStorage.isUnsubmitted(key, tab, state.id);
          if (draftFiles.get(key) !== state) return;
          if (unsubmitted) {
            await restoreAvailableDraftFiles(key, state);
            return;
          }
          // Let the composer reopen while an older file set still needs verification.
          const deadline = setTimeout(() => showRestoredDraftFiles(key, state, null), 2000);
          const accepted = await outbox.acceptedDraftFiles(key, tab, state.id);
          clearTimeout(deadline);
          if (draftFiles.get(key) !== state) return;
          if (accepted) {
            await readingDraftBackups.get(key);
            await settleDraft(key, accepted.receipt, tab, accepted.deferred);
          } else if (accepted === null) await restoreAvailableDraftFiles(key, state);
          if (state.restoring) showRestoredDraftFiles(key, state, null);
        }

        async function restoreAvailableDraftFiles(key, state) {
          let stored = await draftStorage.read(key, state.id, state.ids);
          if (draftFiles.get(key) !== state) return;
          const renewed = state.renewal && await state.renewal;
          if (!stored && renewed) stored = await draftStorage.read(key, state.id, state.ids);
          showRestoredDraftFiles(key, state, stored);
        }

        function showRestoredDraftFiles(key, state, stored) {
          if (draftFiles.get(key) !== state) return;
          const expiry = Math.max(state.renewedExpiry || 0, stored?.expiresAt || 0);
          const files = stored && expiry > Date.now() ? stored.files.slice(0, state.count) : [];
          files.forEach((file, index) => draftFileIds.set(file, stored.ids[index]));
          stagedFiles.restore(key, files);
          const missing = state.count - files.length;
          state.missing = missing ? { id: state.missing?.id || crypto.randomUUID(), count: missing } : null;
          state.restoring = false;
          if (files.length) state.expiresAt = expiry;
          updateDraftFileMetadata(key, state);
          if (currentAgentKey() === key) showControls();
        }

        function expireDraftFiles(key) {
          const state = draftFiles.get(key);
          const cutoff = Date.now();
          if (state?.restoring || !state?.expiresAt || state.expiresAt > cutoff) return false;
          stagedFiles.clear(key);
          const expired = { id: state.id, ids: [], count: state.count, revision: state.revision,
            missing: { id: state.missing?.id || crypto.randomUUID(), count: state.count } };
          draftFiles.set(key, expired);
          void draftStorage.removeExpired(key, cutoff);
          updateDraftFileMetadata(key, expired);
          return true;
        }

        function updateDraftFileMetadata(key, state) {
          const saved = readDraftMetadata(key);
          if (saved && saved.draft_files_id === state.id) {
            void writeDraftMetadata(key, { ...saved, ...draftFileFields(state) });
          }
        }

        function touchDraftFiles(key, state) {
          const ids = stagedFiles.filesFor(key).map(file => draftFileIds.get(file));
          if (!ids.length) return;
          state.expiresAt = draftStorage.expires();
          void draftStorage.touch(key, state.id, ids, state.expiresAt);
        }

        function draftFileFields(state) {
          return { file_count: state?.count || 0, draft_files_id: state?.id, draft_file_ids: state?.ids,
            draft_files_revision: state?.revision,
            draft_files_expiry: state?.expiresAt, missing_files_id: state?.missing?.id, missing_files_count: state?.missing?.count };
        }

        function readDraftMetadata(key) {
          if (draftBackups.get(key)) return draftBackups.get(key);
          try { return JSON.parse(sessionStorage.getItem(draftKey(key))); } catch { return null; }
        }

        function clearDraftSession(key, expected, discardRevision) {
          try {
            const storageKey = draftKey(key);
            if (discardRevision) {
              const current = sessionStorage.getItem(storageKey);
              if (!current || (JSON.parse(current)?.draft_files_revision || 0) >= discardRevision) return true;
              if (!expected || current !== JSON.stringify(expected)) return false;
            }
            sessionStorage.removeItem(storageKey);
            return true;
          } catch { return false; }
        }

        function writeDraftMetadata(key, value) {
          const storageKey = draftKey(key);
          try {
            sessionStorage.setItem(storageKey, JSON.stringify(value));
          } catch {
            if (!value.file_count && !draftBackups.get(key)) return false;
            draftBackups.set(key, value);
            return draftStorage.writeMetadata(key, value.text || value.file_count || value.review_context?.length ? value : null)
              .then(written => {
                if (written && draftBackups.get(key) === value) {
                  try { sessionStorage.removeItem(storageKey); } catch {}
                }
                return written;
              });
          }
          if (draftBackups.get(key)) {
            draftBackups.set(key, null);
            return draftStorage.writeMetadata(key, null);
          }
          return true;
        }

        function saveDraft(key = currentAgentKey(), open = Boolean(editorKey)) {
          if (!key || readingDraftBackups.has(key)) return;
          try {
            const preview = speech.draft();
            const [start, end, direction] = preview?.selection || promptSelection();
            const value = { text: preview?.text ?? turnPrompt.value, start, end, direction, open, stamp: draftStamp,
              ...draftFileFields(draftFiles.get(key)),
              skills: skills.snapshot(), review_context: reviewContext, focus: composer.contains(document.activeElement) ? document.activeElement.id : "" };
            void Promise.resolve(writeDraftMetadata(key, value)).then(saved => {
              if (currentAgentKey() !== key || draftStamp !== value.stamp) return;
              if (!saved && value.file_count) stagedFiles.showError(draftSaveWarning);
              else if (saved && byId("task-upload-error").textContent === draftSaveWarning) stagedFiles.showError("");
            });
          } catch {}
        }

        function stageReviewContext(key, context) {
          if (!context?.id || !context?.label || !context?.text) throw new Error("The context could not be saved.");
          const stored = JSON.parse(sessionStorage.getItem(draftKey(key)) || "{}");
          const attached = Array.isArray(stored.review_context) ? stored.review_context : [];
          if (attached.some(item => item.id === context.id)) return;
          const stamp = crypto.randomUUID();
          const next = [...attached, { ...context, draft_reference_id: crypto.randomUUID() }];
          sessionStorage.setItem(draftKey(key), JSON.stringify({ ...stored, review_context: next, stamp }));
          if (agentRoute(current)?.key === key) {
            reviewContext = next;
            changeDraft();
            showReviewContext();
          }
        }

        function showReviewContext() {
          reviewContextPanel.replaceChildren();
          reviewContextPanel.hidden = !reviewContext.length;
          for (const context of reviewContext) {
            const details = document.createElement("details");
            const summary = document.createElement("summary");
            summary.textContent = "Pull request context · " + context.label;
            const preview = document.createElement("pre");
            preview.textContent = context.text;
            const remove = document.createElement("button");
            remove.type = "button";
            remove.textContent = "Remove context";
            remove.addEventListener("click", () => {
              reviewContext = reviewContext.filter(item => item.id !== context.id);
              changeDraft();
              showReviewContext();
              turnPrompt.focus({ preventScroll: true });
            });
            details.append(summary, preview, remove);
            reviewContextPanel.append(details);
          }
        }

        let composerAttachmentMarkup = "";

        function syncComposerAttachments() {
          const collection = view.querySelector(".task-agent-nav > [data-attachment-collection]");
          const currentCollection = editorAttachments.querySelector("[data-attachment-collection]");
          const markup = collection?.outerHTML || "";
          if (currentCollection?.open && currentCollection.dataset.attachmentCollection === collection?.dataset.attachmentCollection) {
            return;
          }
          if (markup === composerAttachmentMarkup) return;
          composerAttachmentMarkup = markup;
          const copy = collection?.cloneNode(true);
          if (copy) {
            copy.open = false;
            const trigger = copy.querySelector("summary");
            const icon = byId("task-composer-attachment-icon").content.cloneNode(true);
            trigger.replaceChildren(icon, trigger.querySelector("span"));
            trigger.setAttribute("aria-label", "Show attachments");
            trigger.title = "Attachments";
          }
          editorAttachments.replaceChildren(...(copy ? [copy] : []));
          editorAttachments.hidden = !copy;
          attachments.decorate(editorAttachments);
        }

        function changeDraft(touchFiles = true) {
          draftStamp = crypto.randomUUID();
          const key = currentAgentKey();
          const state = draftFiles.get(key);
          if (touchFiles && state?.id && !expireDraftFiles(key)) {
            if (state.restoring) {
              state.renewal = draftStorage.renew(key, state.id, state.ids, Date.now()).then(expiry => {
                if (expiry && draftFiles.get(key) === state) {
                  state.renewedExpiry = expiry;
                  state.expiresAt = Math.max(state.expiresAt || 0, expiry);
                  updateDraftFileMetadata(key, state);
                  if (currentAgentKey() === key) showControls();
                }
                return expiry;
              });
            } else touchDraftFiles(key, state);
          }
          saveDraft();
          showControls();
        }

        function promptSelection() {
          return [turnPrompt.selectionStart, turnPrompt.selectionEnd, turnPrompt.selectionDirection];
        }

        function focusPrompt(selection = promptSelection()) {
          turnPrompt.focus({ preventScroll: true });
          turnPrompt.setSelectionRange(...selection);
        }

        function syncEditorMode() {
          const selection = promptSelection();
          if (!editorKey || panelEditor.matches) {
            if (editor.open) {
              attachments.closeEditorPreview();
              editor.close();
            }
            if (editorBody.parentElement !== editorSlot) editorSlot.append(editorBody);
          } else {
            if (!editor.open) {
              editor.querySelector(".task-editor-layout").append(editorBody);
              editor.showModal();
            }
            positionEditor();
          }
          syncComposerAttachments();
          editorSlot.toggleAttribute("data-expanded", Boolean(editorKey) && panelEditor.matches);
          editorOpen.hidden = editor.open;
          linkedAgents.disabled = Boolean(editorKey);
          const label = !panelEditor.matches ? "Open full-screen editor" : editorKey
            ? "Collapse editor" : "Expand editor to panel height";
          editorOpen.querySelector("span").textContent = editorOpen.title = label;
          editorOpen.setAttribute("aria-expanded", String(Boolean(editorKey)));
          if (editorKey) focusPrompt(selection);
        }

        function openEditor() {
          const selected = agentRoute(current);
          if (!selected || composer.hidden || editorKey) return;
          editorKey = selected.key;
          syncEditorMode();
          saveDraft();
        }

        function positionEditor() {
          const viewport = window.visualViewport;
          if (!editor.open || !viewport) return;
          for (const [property, value] of Object.entries({
            height: viewport.height, width: viewport.width, top: viewport.offsetTop, left: viewport.offsetLeft,
          })) editor.style.setProperty("--editor-" + property, value + "px");
        }

        function closeEditor(restoreFocus = true) {
          if (!editorKey) return;
          const selection = promptSelection();
          const key = editorKey;
          editorKey = "";
          syncEditorMode();
          saveDraft(key, false);
          if (restoreFocus && !composer.hidden) focusPrompt(selection);
        }

        const linkedPicker = byId("task-linked-picker");
        const skillPicker = byId("task-skill-picker");
        for (const panel of [linkedPicker, skillPicker]) {
          const button = panel === linkedPicker ? linkedAgents : byId("task-skill-button");
          const position = () => {
            if (!panel.matches(":popover-open")) return;
            const viewport = window.visualViewport;
            const left = (viewport?.offsetLeft || 0) + 8;
            const top = Math.max((viewport?.offsetTop || 0) + 8, editor.open ? 8 :
              (document.querySelector(".header-row")?.getBoundingClientRect().bottom || 0) + 8);
            const right = left + (viewport?.width || innerWidth) - 16;
            const bottom = (viewport?.offsetTop || 0) + (viewport?.height || innerHeight) - 8;
            const anchor = button.getBoundingClientRect();
            const queueStatus = panel === linkedPicker && !editor.open &&
              byId("queue-summary")?.querySelector(".conversation-status");
            const statusBottom = queueStatus && queueStatus.getBoundingClientRect().bottom;
            const limit = statusBottom > top && anchor.top - statusBottom >= 100 ? statusBottom + 4 : top;
            const above = Math.max(0, anchor.top - limit - 8);
            const below = Math.max(0, bottom - anchor.bottom - 8);
            const up = above >= Math.min(180, below);
            panel.style.width = Math.min(panel === linkedPicker ? 360 : 320, right - left, composer.clientWidth - (innerWidth < 900 ? 12 : 0)) + "px";
            panel.style.maxHeight = Math.min(innerWidth < 900 ? 520 : 340, up ? above : below) + "px";
            panel.style.left = Math.max(left, Math.min(anchor.left, right - panel.offsetWidth)) + "px";
            panel.style.top = Math.max(top, up ? anchor.top - panel.offsetHeight - 8 : anchor.bottom + 8) + "px";
          };
          const observer = new ResizeObserver(position);
          for (const node of [panel, composer, button]) observer.observe(node);
          panel.addEventListener("toggle", position);
          document.addEventListener("scroll", position, true);
          window.visualViewport?.addEventListener("resize", position);
          window.visualViewport?.addEventListener("scroll", position);
          panel.addEventListener("beforetoggle", event => {
            const open = event.newState === "open";
            if (panel === linkedPicker) linkedAgents.setAttribute("aria-expanded", String(open));
            if (!open) return;
            if (panel === linkedPicker) skills.close();
            else linkedPicker.hidePopover();
            const files = editorAttachments.querySelector("details[open]");
            if (files) files.open = false;
          });
        }
        editorAttachments.addEventListener("toggle", event => {
          if (event.target.open) {
            skills.close();
            linkedPicker.hidePopover();
          }
        }, true);
        editorOpen.addEventListener("click", () => editorKey ? closeEditor() : openEditor());
        byId("task-editor-close").addEventListener("click", () => closeEditor());
        editor.addEventListener("cancel", event => {
          event.preventDefault();
          closeEditor();
        });
        view.addEventListener("keydown", event => {
          if (event.defaultPrevented || event.isComposing || event.keyCode === 229 || !editorKey || byId("task-editor-preview").open) return;
          const modal = event.target.closest("dialog:modal");
          if (modal && modal !== editor) return;
          if (event.key === "Escape") {
            event.preventDefault();
            closeEditor();
          } else if (event.key === "Tab" && editor.open) {
            const controls = [...editor.querySelectorAll("button:not(:disabled), textarea:not(:disabled), input:not(:disabled), select:not(:disabled), summary, a[href], [tabindex='0']")]
              .filter(control => control.getClientRects().length && control.tabIndex >= 0);
            const first = controls[0], last = controls.at(-1);
            if (event.shiftKey ? document.activeElement === first : document.activeElement === last) {
              event.preventDefault();
              (event.shiftKey ? last : first)?.focus();
            }
          }
        });
        panelEditor.addEventListener("change", syncEditorMode);
        syncEditorMode();
        window.visualViewport?.addEventListener("resize", positionEditor);
        window.visualViewport?.addEventListener("scroll", positionEditor);
        composer.addEventListener("focusin", () => saveDraft());
        window.addEventListener("pagehide", () => { if (!composer.hidden) saveDraft(); });
        turnPrompt.addEventListener("input", () => changeDraft());
        for (const name of ["select", "keyup", "pointerup"]) turnPrompt.addEventListener(name, () => saveDraft());

        function showRestoredDraftControls(route) {
          if (composer.hidden) return;
          if (restoreEditor && !route.summary && !route.attachment) {
            restoreEditor = false;
            openEditor();
          }
          if (!restoreControls) return;
          const { focus, skills: openSkills } = restoreControls;
          restoreControls = null;
          if (typeof openSkills === "string") skills.restore(openSkills, focus === "task-skill-button");
          const control = focus && byId(focus);
          if (control && composer.contains(control) && control !== turnPrompt &&
              !control.disabled && control.getClientRects().length) control.focus({ preventScroll: true });
          if (control === turnPrompt) focusPrompt();
        }

        function revealReviewDraft() {
          if (!focusDraftKey) return;
          if (location.hash !== agentHash(focusDraftKey)) {
            focusDraftKey = "";
            return;
          }
          if (focusDraftKey !== currentAgentKey() || composer.hidden) return;
          panels.showConversation();
          if (!turnPrompt.getClientRects().length) return;
          focusDraftKey = "";
          focusPrompt();
        }

        function focusReviewDraft(key) {
          focusDraftKey = key;
          requestAnimationFrame(revealReviewDraft);
        }

        function headerLink(selector, href, disabled = false) {
          const link = headerAction(selector);
          link.hidden = !href;
          if (href && !disabled) link.href = href;
          else link.removeAttribute("href");
          if (disabled) link.setAttribute("aria-disabled", "true");
          else link.removeAttribute("aria-disabled");
        }

        function conversationSettings() {
          return panelPayload("conversation")?.body.querySelector("#task-conversation-settings");
        }

        function updateMenuDetails(result) {
          const { archived, projectKey, projectName, running, templateName, title, queued } = result.dataset;
          const busy = running === "true";
          const lifecycle = busy ? "Stops run and archives" : Number(queued) ? queued + " queued" : title;
          byId("conversation-project-detail").textContent = projectName || projectKey;
          byId("conversation-new-agent-detail").textContent = projectName || projectKey;
          byId("conversation-settings-detail").textContent = archived === "true" ? "Archived read-only history"
            : busy ? "Agent is running" : templateName || "Template";
          byId("conversation-loop-detail").textContent = busy ? "Stop agent first" : "Run on a short schedule";
          byId("conversation-edit-detail").textContent = busy ? "Stop agent first" : lifecycle;
          byId("conversation-clone-detail").textContent = title;
          byId("agent-archive-detail").textContent = lifecycle;
        }

        let menuRequest;
        headerActions.addEventListener("toggle", () => {
          menuRequest?.abort();
          if (!headerActions.open) return;
          menuRequest = new AbortController();
          const { signal } = menuRequest;
          const key = agentRoute(current)?.key;
          const projectKey = fragment.firstElementChild?.dataset.projectKey;
          const currentMenu = () => !signal.aborted && headerActions.open && agentRoute(current)?.key === key &&
            fragment.firstElementChild?.dataset.projectKey === projectKey;
          const diff = byId("conversation-diff-detail");
          const review = byId("review-menu-detail");
          if (headerAction("[data-conversation-diff]").getClientRects().length) {
            diff.textContent = "Workspace status unknown";
            request("/projects/" + segment(projectKey) + "/git/status", { signal }).then(({ git }) => {
              if (!currentMenu() || git.truncated) return;
              const count = git.dirty_files;
              diff.textContent = git.dirty ? count + (count === 1 ? " dirty file" : " dirty files") : "Workspace clean";
            }).catch(() => {});
          }
          if (headerAction("[data-review-menu]").getClientRects().length) {
            review.textContent = "Pull requests unavailable";
            request("/agents/" + segment(key) + "/pull-requests", { signal }).then(({ pull_requests }) => {
              if (!currentMenu()) return;
              const count = pull_requests.length;
              review.textContent = count ? count + (count === 1 ? " pull request" : " pull requests") : "No pull requests · Attach one";
            }).catch(() => {});
          }
        });

        function updateHeader() {
          const result = fragment.firstElementChild;
          heading.textContent = result?.dataset.title || "Agent";
          subtitle.textContent = result?.dataset.subtitle || "";
          const active = agentRoute(current);
          const available = Boolean(result?.hasAttribute("data-agent-result") && active && !active.attachment);
          headerCopy.hidden = headerActions.hidden = !available;
          if (!available) {
            headerActions.open = false;
            return;
          }
          const { archived, originalPeer, projectKey, running, scheduleKey } = result.dataset;
          const base = archived === "true" ? "" : agentHash(active.key);
          const peer = active.key.includes("/");
          const projectLink = action => base && projectKey ? projectHref(projectKey, action, "worktree", active.key) : "";
          headerLink("[data-conversation-project]", projectKey ? projectHref(projectKey, "", "worktree", active.key) : "");
          headerLink("[data-conversation-new-agent]", projectLink("agent/new"));
          headerLink("[data-conversation-diff]", projectLink("diff"));
          headerLink("[data-review-menu]", base && !peer ? base + "/pr-diffs" : "");
          headerLink("[data-conversation-loop]", base && !peer && !scheduleKey ? base + "/loop" : "", running === "true");
          headerLink("[data-conversation-edit]", base && originalPeer !== "true" ? base + "/edit" : "", running === "true");
          headerLink("[data-conversation-clone]", base && originalPeer !== "true" && running !== "true" ? base + "/clone" : "");
          headerAction("[data-agent-archive]").hidden = !base;
          updateMenuDetails(result);
          const focused = document.activeElement;
          if (headerActions.open && focused.matches('[role="menuitem"]') && headerActions.contains(focused) &&
              (focused.hidden || focused.getAttribute("aria-disabled") === "true")) headerTrigger.focus({ preventScroll: true });
        }

        function closeHeaderActions() {
          headerActions.open = false;
          headerTrigger.focus({ preventScroll: true });
        }

        headerActions.addEventListener("keydown", event => {
          if (event.key === "Escape" && headerActions.open) {
            event.preventDefault();
            closeHeaderActions();
            return;
          }
          if (!["ArrowDown", "ArrowUp", "Home", "End"].includes(event.key)) return;
          event.preventDefault();
          if (!headerActions.open) headerActionsHash = location.hash;
          headerActions.open = true;
          const items = [...headerActions.querySelectorAll('[role="menuitem"]:not([hidden], [aria-disabled="true"])')]
            .filter(item => item.getClientRects().length);
          const index = items.indexOf(document.activeElement);
          const last = items.length - 1;
          const next = event.key === "Home" ? 0 : event.key === "End" ? last :
            event.key === "ArrowDown" ? (index + 1) % items.length : index <= 0 ? last : index - 1;
          items[next]?.focus();
        });
        headerActions.addEventListener("click", event => {
          if (!headerActions.open && headerTrigger.contains(event.target)) headerActionsHash = location.hash;
          if (event.target.closest("a[href]")) closeHeaderActions();
        });
        document.addEventListener("click", event => {
          if (!headerActions.contains(event.target)) headerActions.open = false;
        });
        headerAction("[data-conversation-refresh]").addEventListener("click", () => {
          closeHeaderActions();
          void refreshShell();
        });
        headerAction("[data-conversation-settings]").addEventListener("click", () => {
          const settings = conversationSettings();
          closeHeaderActions();
          if (!settings) return;
          panels.showConversation();
          settings.hidden = false;
          settings.querySelector("#task-settings-title").focus({ preventScroll: true });
        });
        view.addEventListener("click", event => {
          if (!event.target.closest("[data-close-settings]")) return;
          conversationSettings().hidden = true;
          headerTrigger.focus({ preventScroll: true });
        });
        view.addEventListener("keydown", event => {
          if (event.key !== "Tab" || event.defaultPrevented) return;
          const settings = event.target.closest("#task-conversation-settings");
          if (!settings || getComputedStyle(settings).position !== "fixed") return;
          const buttons = settings.querySelectorAll("button:enabled");
          const first = buttons[0], last = buttons[buttons.length - 1];
          if (event.shiftKey ? event.target === first || event.target.id === "task-settings-title" : event.target === last) {
            event.preventDefault();
            (event.shiftKey ? last : first).focus();
          }
        });
        headerCopy.addEventListener("click", async () => {
          const key = agentRoute(current)?.key;
          if (!key) return;
          if (!navigator.clipboard?.writeText) {
            headerFeedback.textContent = "Copy unavailable in this browser";
            return;
          }
          headerFeedback.textContent = "";
          try {
            await navigator.clipboard.writeText(key);
            if (agentRoute(current)?.key === key) confirmCopy(headerCopy, "Session ID copied");
          } catch {
            if (agentRoute(current)?.key === key) headerFeedback.textContent = "Copy failed";
          }
        });

        let contextPending = false;
        let contextAttempt = null;
        async function contextAction(button) {
          const { contextAction: action, signalId } = button.dataset;
          const key = agentRoute(current)?.key;
          if (!key || contextPending) return;
          const source = `/agents/${segment(key)}`;
          const clone = action === "new" || action === "handoff";
          const archive = action === "archive";
          if (archive) {
            const confirmed = await window.confirmTychoAction(button, {
              confirmTitle: "Archive this agent?",
              confirmDescription: "Tycho will move this agent to the archive. Its saved conversations and summaries will remain available.",
              confirmLabel: "Archive agent"
            });
            if (!confirmed || agentRoute(current)?.key !== key || contextPending) return;
          }
          let target = archive ? source : source + "/context-pressure/" + action;
          let body = action === "acknowledge" ? { signal_id: signalId } : {};
          if (clone) {
            target = source + "/clone";
            if (contextAttempt?.key !== key || contextAttempt?.action !== action) {
              contextAttempt = { key, action, id: crypto.randomUUID() };
            }
            const archiveSource = fragment.querySelector("[data-context-pressure]")?.dataset.archiveSource === "true";
            body = { archive_source: archiveSource, context_handoff: action === "handoff", start: action === "handoff", client_request_id: contextAttempt.id };
            const schedule = fragment.firstElementChild?.dataset.scheduleKey;
            if (archiveSource && schedule) Object.assign(body, { replace_schedule_target: true, expected_schedule_key: schedule });
          }
          if (action === "clear" || action === "retry") target = source + "/context-replacement-recovery/" + action;
          contextPending = true;
          try {
            const reply = await request(target, { method: archive ? "DELETE" : "POST", body: JSON.stringify(body) });
            contextAttempt = null;
            if (agentRoute(current)?.key !== key) return;
            if (clone && reply.agent?.key) location.hash = agentHash(reply.agent.key);
            else {
              await reloadAgent(key);
              headerTrigger.focus({ preventScroll: true });
            }
          } catch (error) {
            if (error.status >= 400 && error.status < 500) contextAttempt = null;
            if (agentRoute(current)?.key === key) {
              const status = fragment.querySelector("[data-conversation-feedback]");
              if (status) status.textContent = error.message;
              else agentStatus.textContent = error.message;
            }
          } finally {
            contextPending = false;
          }
        }
        fragment.addEventListener("click", event => {
          const button = event.target.closest("[data-context-action]");
          if (button) void contextAction(button);
        });
        fragment.addEventListener("click", async event => {
          const button = event.target.closest("[data-summary-refresh]");
          if (!button || button.getAttribute("aria-busy") === "true") return;

          const hash = location.hash;
          button.setAttribute("aria-busy", "true");
          try {
            await reloadAgent();
            if (location.hash === hash) fragment.querySelector("[data-summary-latest]")?.click();
          } finally {
            button.removeAttribute("aria-busy");
          }
        });
        headerAction("[data-agent-archive]").addEventListener("click", () => {
          closeHeaderActions();
          const key = agentRoute(current)?.key;
          if (key) location.hash = agentHash(key) + "/archive";
        });

        function readableRun() {
          if (document.hidden || !document.hasFocus() || location.hash !== current || !conversation.isReadingRecent()) return "";
          return fragment.firstElementChild?.dataset.unreadRun;
        }

        function scheduleReading() {
          const route = agentRoute(current);
          const runId = route && !route.attachment && !route.summary && readableRun();
          if (readTimer && scheduledRead === runId) return;
          clearTimeout(readTimer);
          readTimer = null;
          if (!runId || runId === acknowledged) return;
          scheduledRead = runId;
          const readGeneration = generation;
          readTimer = setTimeout(async () => {
            readTimer = null;
            if (generation !== readGeneration || readableRun() !== runId) return;
            try {
              await request("/agents/" + segment(route.key) + "/reading", {
                method: "PUT", body: JSON.stringify({ run_id: runId })
              });
              if (generation === readGeneration) acknowledged = runId;
              void agentRead?.();
            } catch {
              // The next successful Conversation refresh can retry the same run.
            }
          }, 1200);
        }

        function showControls() {
          const selected = agentRoute(current);
          const agent = fragment.firstElementChild?.dataset;
          const running = agent?.running === "true";
          const stopping = agent?.stopping === "true";
          const pending = actionPending.has(selected?.key);
          const submission = selected?.key && outbox.read(selected.key);
          const shared = submission?.body && submission;
          const submitted = outbox.draftSubmission(selected?.key);
          const key = selected?.key;
          const sending = messageRequests.has(key) || preparingFiles.has(key);
          const disabled = pending || Boolean(turnAttempt) || Boolean(shared || submitted) || sending;
          const readingBackup = readingDraftBackups.has(key);
          const checkingDraft = checkingDrafts.has(key) || readingBackup;
          turnPrompt.readOnly = readingBackup;
          expireDraftFiles(key);
          const files = draftFiles.get(key);
          clearTimeout(draftExpiryTimer);
          if (files?.expiresAt && !files.restoring) {
            draftExpiryTimer = setTimeout(showControls, Math.max(0, files.expiresAt - Date.now()));
          }
          const readOnly = Boolean(selected?.attachment || agent?.archived === "true");
          stop.hidden = Boolean(selected?.attachment) || (agent?.stoppable !== "true" && !stopping);
          stop.textContent = stopping ? "Stopping…" : "Stop";
          stop.disabled = disabled || stopping;
          composer.hidden = !agent || readOnly || agent.recovery === "true" || inquiries.blocksComposer();
          const hasDraft = Boolean(turnPrompt.value.trim() || files?.count || reviewContext.length);
          start.hidden = composer.hidden || agent?.canStart !== "true" || hasDraft;
          start.disabled = disabled;
          const savedFiles = fragment.querySelector("[data-agent-extra-controls]");
          if (savedFiles) savedFiles.hidden = !composer.hidden || Boolean(selected?.attachment) || !savedFiles.childElementCount;
          if (composer.hidden && editorKey) closeEditor(false);
          send.disabled = disabled || checkingDraft || Boolean(files?.restoring);
          stagedFiles.render(checkingDraft ? undefined : key, send.disabled, submission, files?.id);
          const missingCount = files?.missing?.count;
          const warning = files?.restoring ? "Restoring attached files…" : missingCount
            ? "Reload cleared " + missingCount + " unsent " + (missingCount === 1 ? "file." : "files.") +
              " Reattach any you still need before sending." : "";
          if (missingFilesStatus.textContent !== warning) missingFilesStatus.textContent = warning;
          skills.controls(disabled || composer.hidden);
          speech.controls(!disabled && !composer.hidden && !["blocked", "awaiting-input"].includes(agent?.status));
          linkedAgents.hidden = !linkedPicker.childElementCount;
          if (composer.hidden || linkedAgents.hidden || linkedAgents.disabled) linkedPicker.hidePopover();
          byId("task-running-indicator").hidden = !running;
          const label = sending ? "Sending…" : running ? "Queue" : "Send prompt";
          if (send.textContent !== label) send.textContent = label;
          turnPrompt.placeholder = running ? "Queue another prompt" : "Send a prompt";
          retryAction.hidden = removeAction.hidden = Boolean(selected?.attachment) || (!turnAttempt && !shared && !submitted) || pending || sending;
        }

        function saveTurn(value, key) {
          try {
            if (value) sessionStorage.setItem(turnKey(key), JSON.stringify(value));
            else sessionStorage.removeItem(turnKey(key));
          } catch {}
          if (agentRoute(current)?.key === key) turnAttempt = value;
        }

        async function submitTurn(attempt) {
          const selected = agentRoute(current);
          if (!selected || !fragment.firstElementChild || actionPending.has(selected.key)) return;
          const { key } = selected;
          saveTurn(attempt, key);
          actionPending.add(key);
          actionError.textContent = "";
          showControls();
          try {
            const reply = await request("/agents/" + segment(key) + "/" + attempt.action, {
              method: "POST", body: JSON.stringify(attempt.body)
            });
            if (reply?.agent?.key !== key) throw new Error("The action reply could not be confirmed.");
            saveTurn(null, key);
          } catch (error) {
            if ([400, 404, 409, 422].includes(error.status)) saveTurn(null, key);
            if (agentRoute(current)?.key === key) actionError.textContent = error.message;
          } finally {
            actionPending.delete(key);
            showControls();
          }

          if (agentRoute(current)?.key === key) reloadAgent();
        }

        function messageAttempt(key) {
          const stored = key && outbox.read(key);
          return stored?.body ? stored : null;
        }

        function draftAfterSettlement(draft, receipt, stamp) {
          if (!draft) return null;
          const accepted = receipt.outcome === "accepted";
          const clearText = accepted && draft.stamp === receipt.draft_stamp;
          const clearFiles = Boolean(receipt.draft_files_id && draft.draft_files_id === receipt.draft_files_id);
          const warning = draft.missing_files_id ?
            { id: draft.missing_files_id, count: draft.missing_files_count || draft.file_count } : null;
          const sentWarning = warning?.id === receipt.missing_files_id;
          const clearWarning = warning && (accepted && (clearText || sentWarning) || clearFiles && !sentWarning);
          const previous = draft.review_context || [];
          const ids = receipt.review_context_ids || [];
          const remaining = !accepted ? previous : clearText ? [] : previous.filter(item => !ids.includes(item.draft_reference_id));
          if (!clearText && !clearFiles && !clearWarning && remaining.length === previous.length) return null;

          const next = { ...draft, review_context: remaining };
          if (clearFiles) {
            const missing = clearWarning ? null : warning;
            Object.assign(next, draftFileFields({ count: missing?.count || 0, missing, revision: draft.draft_files_revision }));
          } else if (clearWarning) {
            Object.assign(next, { file_count: draft.file_count - warning.count, missing_files_id: undefined, missing_files_count: undefined });
          }
          if (clearText) Object.assign(next, { text: "", start: 0, end: 0, stamp });
          return { next, clearText, clearFiles, clearWarning };
        }

        async function retryDraftCleanups(key, tab) {
          if (!tab) return;
          const pending = await outbox.draftCleanups(key, tab);
          if (draftStorage.currentTab() !== tab) return;
          for (const receipt of pending) void settleDraft(key, receipt, tab, true);
        }

        async function settleDraft(key, receipt, tab, deferred = false) {
          if (receipt.draft_tab && receipt.draft_tab !== tab) return false;
          if (readingDraftBackups.has(key)) return false;
          if (receipt.outcome !== "rejected" && !readDraftMetadata(key) && !draftBackups.has(key)) {
            await readDraftBackup(key);
          }
          const active = agentRoute(current);
          const visible = active?.key === key && !active.attachment;
          let cleaned = true;
          let removedFiles = true;
          if (receipt.outcome !== "rejected") {
            const saved = readDraftMetadata(key);
            const state = draftFiles.get(key);
            const live = visible ? { ...saved, stamp: draftStamp, review_context: reviewContext } : saved;
            const draft = state ? { ...live, ...draftFileFields(state) } : live;
            const stamp = crypto.randomUUID();
            const disk = draftAfterSettlement(saved, receipt, stamp);
            const view = draftAfterSettlement(draft, receipt, stamp);
            // The receipt keeps the submitted set ID after the draft clears it.
            if (receipt.draft_files_id) {
              removedFiles = draftStorage.removeSettled(key, receipt.draft_files_id, draft);
            }
            if (view?.clearFiles) {
              stagedFiles.clear(key);
              const missing = view.next.missing_files_id ? { id: view.next.missing_files_id, count: view.next.missing_files_count } : null;
              draftFiles.set(key, { count: view.next.file_count, missing, revision: view.next.draft_files_revision });
            } else if (view?.clearWarning) {
              if (state) {
                state.count = view.next.file_count;
                state.missing = null;
              }
              if (!view.next.file_count && !receipt.draft_files_id) removedFiles = draftStorage.remove(key);
            }
            if (disk) {
              cleaned = writeDraftMetadata(key, disk.next);
              if (!cleaned) {
                if (!disk.next.text && !disk.next.file_count && !disk.next.review_context.length) {
                  try {
                    sessionStorage.removeItem(draftKey(key));
                    cleaned = true;
                  } catch {}
                }
              }
            }
            if (visible && view) {
              if (view.clearText) {
                turnPrompt.value = "";
                draftStamp = stamp;
              }
              reviewContext = view.next.review_context;
              showReviewContext();
            }
          }

          // Keep the receipt available until the stored draft and the guard are clear.
          const metadataCleared = Boolean(await cleaned);
          const complete = metadataCleared && Boolean(await removedFiles);
          if (deferred) {
            if (complete) void outbox.forgetDraftCleanup(key, tab, receipt.id);
          } else {
            void outbox.forgetDraftSubmission(key, receipt.id, complete).then(removed => {
              if (removed) return outbox.forgetSettlement(key, tab, receipt.id);
            });
          }
          if (visible && currentAgentKey() === key) {
            if (!messageAttempt(key) && actionError.textContent === "Action not confirmed.") actionError.textContent = "";
            showControls();
          }
          return { metadataCleared, complete };
        }

        function syncOutbox(key, value = outbox.read(key), submittedId) {
          const active = outbox.read(key);
          if (value?.draft_stamp && value.outcome) {
            void draftStorage.tab().then(tab => settleDraft(key, value, tab));
          }
          if (value?.id && messageRequests.get(key) === value.id) messageRequests.delete(key);
          if (agentRoute(current)?.key !== key) return;
          if (value?.outcome && active?.id === value.id && (!submittedId || value.id === submittedId)) actionError.textContent = "";
          if ((active?.body || outbox.draftSubmission(key)) && !messageRequests.has(key) && !actionError.textContent) {
            actionError.textContent = "Action not confirmed.";
          }
          showControls();
        }

        outbox.subscribe((key, value) => {
          syncOutbox(key, value);
          if (agentRoute(current)?.key === key) reloadAgent();
        });

        function validMessageReply(reply, key, id) {
          return reply?.agent?.key === key && reply.accepted && reply.client_request_id === id &&
            Boolean(reply.queue_entry?.id || reply.run_id);
        }

        async function resolveMessage(key, id, outcome) {
          const resolved = await outbox.resolve(key, id, outcome);
          if (resolved) {
            syncOutbox(key, resolved);
            if (outcome === "accepted") agentChanged();
            void draftStorage.tab().then(tab => retryDraftCleanups(key, tab));
          }
          return Boolean(resolved);
        }

        function reconcileMessage(key) {
          const attempt = messageAttempt(key);
          const submission = outbox.draftSubmission(key);
          const pending = attempt?.body?.client_request_id;
          if (pending) void reconcileReceipt(key, pending);
          if (submission && submission.id !== pending) void reconcileReceipt(key, submission.id);
        }

        async function reconcileReceipt(key, id) {
          if (receiptReads.has(id)) return;
          receiptReads.add(id);
          try {
            const reply = await request("/agents/" + segment(key) + "/message-receipts/" + segment(id));
            if (!validMessageReply(reply, key, id)) return;
            if (messageAttempt(key)?.body.client_request_id === id && await resolveMessage(key, id, "accepted")) return;
            const submission = outbox.draftSubmission(key);
            if (submission?.id === id) {
              settleDraft(key, { ...submission, outcome: "accepted" }, await draftStorage.tab());
            }
          } catch {
            // A missing or unavailable receipt keeps the exact action available to retry.
          } finally {
            receiptReads.delete(id);
          }
        }

        async function submitMessage(key, attempt, retry = false) {
          if (messageRequests.has(key)) return;
          const id = attempt.body.client_request_id;
          const origin = displayedHash;
          const submittedFrom = document.activeElement;
          messageRequests.set(key, id);
          actionError.textContent = "";
          showControls();
          try {
            if (attempt.stored_files) {
              attempt = await outbox.hydrate(key);
              if (attempt?.body?.client_request_id !== id || attempt.stored_files) {
                throw Error("The saved attachment could not be read.");
              }
            }
            const sending = await outbox.begin(key, attempt, retry, saved =>
              request("/agents/" + segment(key) + "/messages", { method: "POST", body: JSON.stringify(saved.body) }),
              receipt => settleDraft(key, receipt, attempt.draft_tab)
            );
            if (!sending) return;
            if (currentAgentKey() === key) showControls();
            const reply = await sending.response;
            if (!validMessageReply(reply, key, id)) throw new Error("The action reply could not be confirmed.");
            await resolveMessage(key, id, "accepted");
          } catch (error) {
            if ([400, 404, 409, 422].includes(error.status) && messageAttempt(key)?.body.client_request_id === id) {
              try { await resolveMessage(key, id, "rejected"); }
              catch (storageError) { error = storageError; }
            }
            if (agentRoute(current)?.key === key && (!messageAttempt(key) || messageAttempt(key)?.body.client_request_id === id)) {
              actionError.textContent = error.message;
            }
          } finally {
            if (messageRequests.get(key) === id) {
              messageRequests.delete(key);
              syncOutbox(key, undefined, id);
            }
            if (currentAgentKey() === key && !messageRequests.has(key)) {
              reloadAgent();
              const active = document.activeElement;
              if (displayedHash === origin && !composer.hidden &&
                  (active === submittedFrom || active === document.body)) {
                if (messageAttempt(key)) retryAction.focus({ preventScroll: true });
                else focusPrompt();
              }
            }
          }
        }

        start.addEventListener("click", () => void submitTurn({
          action: "start", body: { client_request_id: crypto.randomUUID() }
        }));
        stop.addEventListener("click", () => void submitTurn({
          action: "stop", body: { run_id: fragment.firstElementChild?.dataset.runId }
        }));
        retryAction.addEventListener("click", () => {
          const key = agentRoute(current)?.key;
          const pending = messageAttempt(key);
          if (pending) void submitMessage(key, pending, true);
          else if (turnAttempt) void submitTurn(turnAttempt);
          else if (key) void reconcileMessage(key);
        });
        removeAction.addEventListener("click", async () => {
          const selected = agentRoute(current);
          if (!selected) return;
          const pending = messageAttempt(selected.key);
          const submission = outbox.draftSubmission(selected.key);
          if (!pending && !turnAttempt && !submission) return;
          if (!window.confirm("Remove this local submission? Check the queue before you send it again.")) return;
          if (pending) await resolveMessage(selected.key, pending.body.client_request_id, "cancelled");
          else if (turnAttempt) saveTurn(null, selected.key);
          else if (submission) settleDraft(selected.key, { ...submission, outcome: "cancelled" }, await draftStorage.tab());
          actionError.textContent = "";
          showControls();
          reloadAgent();
          turnPrompt.focus();
        });
        composer.addEventListener("submit", async event => {
          event.preventDefault();
          speech.finish({ focus: false });
          const key = currentAgentKey();
          if (expireDraftFiles(key)) {
            saveDraft();
            showControls();
            return;
          }
          const prompt = turnPrompt.value;
          const files = stagedFiles.filesFor(key);
          if (!key || (!prompt.trim() && !files.length && !reviewContext.length) || send.disabled) return;
          const introduction = prompt.trim() ? prompt : "Please review the attached pull request context.";
          const instruction = reviewContext.length ? [introduction, ...reviewContext.map(item => item.text)].join("\n\n") : prompt;
          if (new TextEncoder().encode(instruction).length > 128 * 1024) {
            actionError.textContent = "The prompt and its pull request context exceed the size limit.";
            return;
          }
          const running = fragment.firstElementChild?.dataset.running === "true";
          const stamp = draftStamp;
          const draftFileSet = draftFiles.get(key);
          reviewContext = reviewContext.map(item => item.draft_reference_id ? item : { ...item, draft_reference_id: crypto.randomUUID() });
          const reviewContextIds = reviewContext.map(item => item.draft_reference_id);
          saveDraft();
          const body = { prompt: instruction, client_request_id: crypto.randomUUID(), start: !running };
          const retireId = inquiries.retireId();
          if (retireId && !running) body.retire_inquiry_id = retireId;
          try {
            preparingFiles.add(key);
            showControls();
            const tab = await draftStorage.tab();
            if (files.length) body.attachments = await Promise.all(files.map(stagedFiles.encode));
            if (currentAgentKey() === key) {
              skills.close();
              if (editorKey) closeEditor();
            }
            void submitMessage(key, { draft_stamp: stamp, draft_tab: tab, draft_files_id: draftFileSet?.id,
              missing_files_id: draftFileSet?.missing?.id, review_context_ids: reviewContextIds, body });
          } catch (error) {
            if (agentRoute(current)?.key === key) stagedFiles.showError(error.message);
          } finally {
            preparingFiles.delete(key);
            showControls();
          }
        });
        turnPrompt.addEventListener("keydown", event => {
          if (event.key !== "Enter" || event.defaultPrevented || event.isComposing || event.keyCode === 229 ||
              event.altKey || event.repeat || send.disabled) return;
          const submitShortcut = event.metaKey || event.ctrlKey;
          if (!submitShortcut && (event.shiftKey || navigator.maxTouchPoints || matchMedia("(pointer: coarse)").matches)) return;
          event.preventDefault();
          composer.requestSubmit(send);
        });

        const panelScroll = kind => '[data-agent-pane="' + kind + '"] [data-panel-scroll]';

        function panelPayload(kind) {
          const scroll = fragment.querySelector(panelScroll(kind));
          if (scroll?.firstElementChild) panelPayloads.set(kind, { scroll, body: scroll.firstElementChild });
          return panelPayloads.get(kind);
        }

        function reconcilePanels(source, selection, preserve) {
          const extras = fragment.querySelector("[data-agent-extra-controls]");
          const nextExtras = source.querySelector("[data-agent-extra-controls]");
          if (extras && nextExtras) {
            refreshChildren(extras, nextExtras, preserve);
            nextExtras.remove();
          }
          for (const kind of ["conversation", "summary"]) {
            const current = panelPayload(kind);
            const incoming = source.querySelector(panelScroll(kind));
            if (!current || !incoming) continue;
            const { scroll, body } = current;
            const position = [scroll.scrollLeft, scroll.scrollTop];
            const updated = kind === "conversation" && conversation.update(body, incoming);
            if (!updated) refreshChildren(body, incoming, preserve);
            scroll.scrollTo(...position);
            // The panels API also renders panes whose payload is not available here yet.
            incoming.remove();
          }
          panels.render(source, selection);
          for (const kind of ["conversation", "summary"]) panelPayload(kind);
        }

        async function readAgent(route, readGeneration, check = false, reloadImages = false, reuseHistory = false) {
          if (generation !== readGeneration || location.hash !== displayedHash) return;
          clearTimeout(retryTimer);
          readFlight?.abort();
          const controller = new AbortController();
          const signal = AbortSignal.any([controller.signal, AbortSignal.timeout(15000)]);
          readFlight = controller;
          const hash = location.hash;
          const currentRead = () => generation === readGeneration && readFlight === controller && location.hash === hash;
          const endpoint = "/agents/" + segment(route.key);
          try {
            const standalone = route.attachment && !route.key;
            const summaryId = standalone ? null : panels.summaryId(route);
            const metadata = fragment.firstElementChild?.dataset;
            const wasRunning = metadata?.running === "true";
            if (check && !route.attachment && metadata && !wasRunning) {
              const { agent } = await request(endpoint, { signal });
              if (!currentRead()) return;
              if (String(agent.state_revision) === metadata.revision &&
                  (agent.unread ? agent.current_run_id : "") === metadata.unreadRun) {
                void reconcileMessage(route.key);
                scheduleReading();
                return;
              }
            }
            const query = new URLSearchParams();
            if (summaryId !== null) query.set("summary", summaryId);
            if (reuseHistory && snapshot && !route.attachment && metadata?.historyVersion) {
              query.set("history_version", metadata.historyVersion);
            }
            const path = standalone ? attachments.path(route) : "/ui/fragments" + endpoint +
              (query.size ? "?" + query : "");
            const html = await request(path, { accept: "text/html", signal });
            if (!currentRead()) return;
            const trace = globalThis.TychoNotificationTrace;
            const click = trace?.destination;
            const fromNotification = click?.hash === hash && !route.summary && !route.attachment;
            if (fromNotification) void trace.record("request.completed", { request: "conversation", status: 200 }, click.id);
            const scroll = document.scrollingElement;
            const top = scroll.scrollTop;
            let restoreReadingPosition;
            if (snapshot !== html) {
              const template = document.createElement("template");
              template.innerHTML = html;
              const source = template.content.firstElementChild;
              if (!source?.hasAttribute("data-agent-result")) throw new Error("The agent view is unavailable.");
              if (!standalone && wasRunning && source.dataset.running === "false") {
                restoreReadingPosition = conversation.holdReadingPosition();
              }
              const links = source.querySelector("[data-linked-rows]");
              if (links) {
                refreshChildren(linkedPicker, links);
                linkedAgents.querySelector("[data-link-count]").textContent = links.dataset.current;
              } else linkedPicker.replaceChildren();
              const queueNode = source.querySelector("[data-task-queue]");
              queueNode?.remove();
              const inquiry = panelPayload("conversation")?.body.querySelector("[data-inquiry-surface]");
              const nextInquiry = source.querySelector("[data-inquiry-surface]")?.outerHTML || "";
              const retainInquiry = Boolean(inquiry && nextInquiry === inquiryMarkup);
              if (inquiry && !retainInquiry) inquiry.remove();
              const preserve = (node, next) =>
                (retainInquiry && node === inquiry) || attachments.preservePreview(node, next);
              if (standalone) refreshChildren(fragment, template.content, preserve);
              else reconcilePanels(source, route, preserve);
              inquiryMarkup = nextInquiry;
              conversation.ensureMounted();
              attachments.decorate(fragment, reloadImages);
              queue.render(queueNode);
              inquiries.mount(!retainInquiry);
              updateHeader();
              if (!byId("task-editor-preview").open) syncComposerAttachments();
              snapshot = html;
            } else {
              if (reloadImages) attachments.decorate(fragment, true);
              queue.controls();
            }
            if (!route.attachment) queue.refreshComplete();
            if (route.attachment && route.key) attachments.showRoute(route);
            if (route.attachment && !route.key) attachments.openDirectLink(fragment);
            if (fromNotification && fragment.querySelector("#agent-pane-conversation")) {
              void trace.record("conversation.loaded", { count: 1 }, click.id);
              void trace.record("view.rendered", { view: "conversation" }, click.id);
              trace.destination = null;
            }
            retryRead.hidden = true;
            agentStatus.textContent = "";
            if (!route.attachment) void reconcileMessage(route.key);
            showControls();
            if (scroll.scrollTop !== top) scroll.scrollTop = top;
            restoreReadingPosition?.();
            scheduleReading();
            if (wasRunning !== (fragment.firstElementChild?.dataset.running === "true")) activityChanged?.();
            showRestoredDraftControls(route);
            revealReviewDraft();
          } catch (error) {
            const peer = route.key.includes("/");
            const ownerUnavailable = peer && error.status === 502;
            if (!currentRead() || (snapshot && check && !ownerUnavailable)) return;
            clearTimeout(readTimer);
            readTimer = null;
            const trace = globalThis.TychoNotificationTrace;
            const click = trace?.destination;
            if (click?.hash === hash) void trace.record("request.failed", { request: "conversation", status: error.status }, click.id);
            if (peer) {
              conversation.reset("/ui/fragments" + endpoint);
              // Park the dock and its controls before removing the unavailable pane.
              panels.detach();
              panelPayloads.clear();
              fragment.replaceChildren();
              attachments.decorate(fragment);
              queue.render(null);
              updateHeader();
              showControls();
              snapshot = "";
            }
            agentStatus.textContent = error.status === 404 && !route.attachment && !peer ? "Agent not found." : error.message;
            retryRead.hidden = false;
            if (!document.hidden && document.hasFocus() && (!error.status || error.status >= 500)) {
              retryTimer = setTimeout(() => {
                if (!document.hidden && document.hasFocus()) reloadAgent();
              }, 1000);
            }
          } finally {
            if (readFlight === controller) readFlight = null;
          }
        }

        function refresh(replace = false, check = false, reuseHistory = false) {
          const selected = agentRoute(current);
          if (!selected) return;
          const result = !readFlight || replace ? readAgent(selected, generation, check, false, reuseHistory) : undefined;
          return Promise.all([result, attachments.refreshPreviews()]);
        }

        function reloadAgent(key) {
          if (typeof key === "string" && agentRoute(current)?.key !== key) return;
          return refresh(true);
        }

        function reloadAttachment() {
          const selected = agentRoute(current);
          if (selected?.attachment) return readAgent(selected, generation, false, true);
          return reloadAgent();
        }

        function showLoading(selected) {
          if (selected.attachment) {
            agentStatus.textContent = "Loading attachment…";
          } else {
            agentStatus.replaceChildren(byId("task-agent-loading").content.cloneNode(true));
          }
        }

        retryRead.addEventListener("click", () => {
          const selected = agentRoute(current);
          if (!selected) return;
          showLoading(selected);
          reloadAgent();
        });
        document.addEventListener("visibilitychange", scheduleReading);
        window.addEventListener("focus", scheduleReading);
        window.addEventListener("blur", scheduleReading);

        return {
          route, panels, openQuickAgent, creationBack: creation.back, refresh, stageReviewContext,
          focusReviewDraft,
          running: () => !view.hidden && fragment.firstElementChild?.dataset.running === "true",
          onPeer: () => !view.hidden && Boolean(currentAgentKey()?.includes("/")),
          setProjects(catalog) { projects = catalog; }
        };
      }
    };
  JS
end
