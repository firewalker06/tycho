# frozen_string_literal: true

module TnextMermaidFrame
  def self.html(version)
    <<~HTML
      <!doctype html><html lang="en"><meta charset="utf-8">
      <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'">
      <title>Mermaid chart</title>
      <style>body{margin:0}main{overflow:auto}svg{display:block;max-width:100%;height:auto}</style>
      <main id="chart"></main><script src="/ui-mermaid.js?v=#{version}"></script><script>#{SCRIPT}</script>
      </html>
    HTML
  end

  SCRIPT = <<~'JS'
    window.addEventListener("message", async event => {
      if (event.source !== window.parent || event.data?.type !== "mermaid-source") return;
      const { source, light } = event.data;
      const chart = document.getElementById("chart");
      try {
        window.mermaid.initialize({
          startOnLoad: false, securityLevel: "strict", look: "neo",
          theme: light ? "base" : "redux-dark-color",
          ...(light ? { themeVariables: {
            background: "#eceff4", primaryColor: "#eceff4", primaryTextColor: "#2e3440",
            primaryBorderColor: "#4c566a", lineColor: "#4c566a", secondaryColor: "#e5e9f0",
            tertiaryColor: "#88c0d0", secondaryTextColor: "#2e3440", tertiaryTextColor: "#2e3440",
          } } : {}),
          state: { layout: "elk" },
        });
        chart.textContent = source;
        await window.mermaid.run({ nodes: [chart] });
        if (!chart.querySelector("svg")) throw Error("Missing chart");
        const resize = new ResizeObserver(() => parent.postMessage({
          type: "mermaid-rendered", height: Math.ceil(chart.getBoundingClientRect().height)
        }, "*"));
        resize.observe(chart);
      } catch {
        parent.postMessage({ type: "mermaid-failed" }, "*");
      }
    }, { once: true });
  JS
end
