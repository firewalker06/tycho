# frozen_string_literal: true

module TnextStartupAppearance
  CONTROL = <<~HTML
    <div class="appearance-startup">
      <label for="startup-message">Startup text</label>
      <textarea id="startup-message" rows="5" maxlength="8000" placeholder="The factory must grow&#10;Orchestrating the orchestrator" aria-describedby="startup-message-status"></textarea>
      <p id="startup-message-status" role="status"></p>
    </div>
  HTML

  INLINE = <<~'JS'
    const TnextStartup = (() => {
      const key = "hq.remote.startup-message";
      const boot = document.getElementById("boot");
      const field = document.getElementById("boot-message");
      const particles = boot.querySelector(".boot-particles");
      const motion = window.matchMedia?.("(prefers-reduced-motion: reduce)");
      const defaults = ["The factory must grow", "Orchestrating the orchestrator"];
      let value = "";
      let persistent = true;
      let timer;
      try { value = (localStorage.getItem(key) || "").slice(0, 8000); }
      catch { persistent = false; }

      const candidates = value.split(/\r?\n/).map(line => line.trim().slice(0, 240)).filter(Boolean);
      const choices = candidates.length ? candidates : defaults;
      field.textContent = choices[Math.floor(Math.random() * choices.length)];
      const animation = Math.random() < 0.5 ? "legacy" : "curves";
      boot.dataset.animation = animation;

      function emit() {
        if (boot.hidden || boot.hasAttribute("data-failed") || document.documentElement.hasAttribute("data-shell-asset-failed")
          || motion?.matches || animation !== "legacy") return;
        const count = 3 + Math.floor(Math.random() * 3);
        for (let i = 0; i < count; ++i) {
          const particle = document.createElement("i");
          const angle = Math.random() * Math.PI * 2;
          const distance = 104 + Math.random() * 80;
          particle.style.setProperty("--particle-x", (Math.cos(angle) * distance).toFixed(1) + "px");
          particle.style.setProperty("--particle-y", (Math.sin(angle) * distance).toFixed(1) + "px");
          particle.style.setProperty("--particle-size", (4.5 + Math.random() * 6).toFixed(1) + "px");
          particle.style.setProperty("--particle-duration", Math.round(600 + Math.random() * 300) + "ms");
          particle.addEventListener("animationend", () => particle.remove(), { once: true });
          particles.append(particle);
        }
        timer = setTimeout(emit, 100 + Math.random() * 100);
      }
      function syncMotion() {
        clearTimeout(timer);
        particles.replaceChildren();
        emit();
      }
      motion?.addEventListener("change", syncMotion);
      const observer = new MutationObserver(syncMotion);
      observer.observe(boot, { attributes: true, attributeFilter: ["hidden", "data-failed"] });
      observer.observe(document.documentElement, { attributes: true, attributeFilter: ["data-shell-asset-failed"] });
      syncMotion();

      return {
        get value() { return value; },
        get persistent() { return persistent; },
        save(text) {
          value = text.slice(0, 8000);
          try { localStorage.setItem(key, value); persistent = true; }
          catch { persistent = false; }
        }
      };
    })();
  JS

  SETTINGS = <<~'JS'
    function mountStartupSettings(settings) {
      const find = selector => settings.querySelector(selector);
      function status() {
        const node = find("#startup-message-status");
        if (node) node.textContent = TnextStartup.persistent ? ""
          : "Browser storage is unavailable. This message cannot be saved for the next startup.";
      }
      settings.addEventListener("input", event => {
        if (event.target.id !== "startup-message") return;
        TnextStartup.save(event.target.value);
        status();
      });
      return () => {
        const field = find("#startup-message");
        if (field) field.value = TnextStartup.value;
        status();
      };
    }
  JS

  STYLE = <<~'CSS'
    #boot { z-index: 4; }
    .appearance-startup { margin-top: 16px; }
    #boot[data-animation=legacy] { overflow-x: hidden; }
    .boot-particles { position: absolute; inset: -120px; overflow: visible; pointer-events: none;
      mask-image: radial-gradient(circle, transparent 32px, black 36px); }
    .boot-particles i { position: absolute; top: 50%; left: 50%; width: var(--particle-size); height: var(--particle-size);
      border-radius: 50%; background: var(--boot-mark); box-shadow: 0 0 5px var(--boot-muted);
      animation: boot-particle var(--particle-duration) ease-out both; }
    #boot[data-animation=legacy] .boot-mark { position: relative; width: 72px; height: 72px;
      filter: drop-shadow(0 0 15px rgb(255 138 0 / 30%)); animation: startup-rotate 2s ease-in-out infinite; }
    #boot[data-animation=legacy] .boot-orbit { display: none; }
    #boot[data-failed] .boot-mark, [data-shell-asset-failed] .boot-mark { animation-play-state: paused; }
    @keyframes startup-rotate { 0%, 25% { transform: rotate(0); } 100% { transform: rotate(360deg); } }
    @keyframes boot-particle {
      from { transform: translate(-50%, -50%) scale(.7); opacity: .95; }
      55% { opacity: .95; }
      to { transform: translate(calc(-50% + var(--particle-x)), calc(-50% + var(--particle-y))) scale(.2); opacity: 0; }
    }
    @media (prefers-reduced-motion: reduce) {
      #boot[data-animation=legacy] .boot-mark, #boot .boot-particles i { animation: none; }
      #boot .boot-particles { display: none; }
    }
  CSS
end
