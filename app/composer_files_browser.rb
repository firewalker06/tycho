# frozen_string_literal: true

module TnextComposerFilesBrowser
  STYLE = <<~CSS
    #task-composer { position: relative; }
    #task-upload-list-group {
      display: block; margin: 0; padding: 9px; border-radius: 8px;
      border: 1px solid color-mix(in srgb, var(--theme-info, #8be9fd) 42%, var(--border));
      background: color-mix(in srgb, var(--theme-info, #8be9fd) 7%, var(--panel));
    }
    #task-upload-list-group > summary {
      display: flex; align-items: center; justify-content: space-between; gap: 8px; min-width: 0;
      cursor: pointer; list-style: none; color: var(--muted); font-size: 12px;
    }
    #task-upload-list-group > summary::-webkit-details-marker { display: none; }
    #task-upload-list-group > summary strong { color: var(--ink); font-size: 13px; }
    #task-upload-list-group > summary .pending-attachments-toggle { width: 16px; height: 16px; transition: transform 140ms ease; }
    #task-upload-list-group[open] > summary .pending-attachments-toggle { transform: rotate(180deg); }
    @media (max-width: 640px) {
      #task-upload-list-group > summary { min-height: 44px; }
    }
    #task-upload-list {
      display: grid; gap: 7px; margin: 8px 0 0; padding: 0; list-style: none;
    }
    #task-upload-list li {
      display: flex; align-items: center; min-width: 0; gap: 9px;
      border: 1px solid var(--border); border-radius: 8px; background: var(--panel-soft, #44475a); padding: 7px;
    }
    :root[data-appearance="light"] #task-upload-list li { background: var(--panel-soft, #d8dee9); }
    #task-upload-list .attachment-thumb {
      display: inline-grid; flex: 0 0 auto; width: 36px; height: 36px; place-items: center;
      border: 1px solid color-mix(in srgb, var(--theme-info, #8be9fd) 44%, var(--border));
      border-radius: 8px; color: var(--theme-info, #8be9fd); overflow: hidden;
    }
    #task-upload-list .attachment-thumb .icon { width: 18px; height: 18px; }
    #task-upload-list .attachment-thumb img { width: 100%; height: 100%; object-fit: cover; }
    #task-upload-list .attachment-copy { display: grid; min-width: 0; flex: 1 1 auto; gap: 2px; padding: 0; }
    #task-upload-list .attachment-copy span {
      overflow: hidden; white-space: nowrap; text-overflow: ellipsis; font-size: 13px; font-weight: 700;
    }
    #task-upload-list .attachment-copy small { color: var(--muted); font-size: 12px; }
    #task-upload-status { display: grid; gap: 4px; padding: 0; margin: 0; list-style: none; }
    #task-upload-status:empty { display: none; }
    #task-upload-status li { display: flex; flex-wrap: wrap; align-items: baseline; gap: 4px 8px; font-size: 13px; }
    #task-upload-status strong { overflow-wrap: anywhere; }
    #task-composer .upload-location { font-size: 12px; color: var(--ink); }
    #task-composer .upload-location[data-intent="success"] { color: var(--theme-success, var(--ink)); }
    #task-upload-list .icon-button {
      display: inline-grid; place-items: center; flex: 0 0 auto;
      width: 44px; min-width: 44px; min-height: 44px; padding: 0; color: var(--ink);
    }
    #task-upload-list .icon-button:hover:not(:disabled) { background: var(--selected); }
    #task-upload-list .icon-button .icon { width: 20px; height: 20px; }
    :is(#task-missing-files, #task-upload-error).ui-alert {
      margin: 0; padding: 8px 10px; border-radius: 8px; font-size: 13px; line-height: 1.4;
      border: 1px solid color-mix(in srgb, var(--theme-warning, #ffb86c) 55%, var(--border));
      background: color-mix(in srgb, var(--theme-warning, #ffb86c) 9%, var(--panel));
      color: color-mix(in srgb, var(--theme-warning, #ffb86c) 82%, var(--ink));
    }
    #task-upload-error.ui-alert {
      border-color: color-mix(in srgb, var(--theme-danger, #ff5555) 55%, var(--border));
      background: color-mix(in srgb, var(--theme-danger, #ff5555) 9%, var(--panel));
      color: color-mix(in srgb, var(--theme-danger, #ff5555) 82%, var(--ink));
    }
    :is(#task-missing-files, #task-upload-error).ui-alert:empty { display: none; }
    #task-composer [data-file-drop] {
      position: absolute; inset: 0; display: grid; place-items: center; pointer-events: none;
      border: 2px dashed var(--accent); border-radius: 8px; color: var(--ink);
      background: color-mix(in srgb, var(--panel) 90%, transparent); z-index: 2;
    }
  CSS

  SCRIPT = <<~'JS'
    window.mountComposerFiles = ({ form, input, button, list, group, count, error, currentKey, beforeChange, changed }) => {
      const filesByKey = new Map();
      const drop = form.querySelector("[data-file-drop]");
      const kilobyte = 1024;
      const megabyte = 1024 * 1024;
      const fileLimit = 5;
      let renderedKey, renderedFiles, renderedDisabled, renderedSubmission, renderedSet;
      const status = form.querySelector("#task-upload-status");
      let disabled = false;
      const filesFor = key => filesByKey.get(key) || empty;
      const empty = [];
      const showError = text => { error.textContent = text; };
      const nameFor = file => file.name || "attachment";
      const signature = file => JSON.stringify([nameFor(file).trim().toLowerCase(), file.type, file.size, file.lastModified]);
      const isImage = file => Boolean(file.type?.startsWith("image/"));
      const sizeFor = size => size < kilobyte ? size + " B" :
        size < megabyte ? Math.round(size / kilobyte) + " KB" :
        (size / megabyte).toFixed(size >= 10 * megabyte ? 0 : 1) + " MB";
      const previewUrls = new WeakMap();
      const previewFor = file => {
        if (!isImage(file)) return "";
        let url = previewUrls.get(file);
        if (!url) { url = URL.createObjectURL(file); previewUrls.set(file, url); }
        return url;
      };
      const revokePreview = file => {
        const url = previewUrls.get(file);
        if (!url) return;
        URL.revokeObjectURL(url);
        previewUrls.delete(file);
      };
      const parseIcon = svg => {
        const template = document.createElement("template");
        template.innerHTML = svg;
        return template.content.firstElementChild;
      };
      const fileIcon = parseIcon('<svg class="icon" aria-hidden="true" viewBox="0 0 24 24"><path d="M15 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V7Z"></path><path d="M14 2v4a2 2 0 0 0 2 2h4"></path><path d="M10 9H8"></path><path d="M16 13H8"></path><path d="M16 17H8"></path></svg>');
      const removeIcon = parseIcon('<svg class="icon" aria-hidden="true" viewBox="0 0 24 24"><path d="m6 6 12 12M18 6 6 18"></path></svg>');

      function locationLabel(accepted) {
        const label = document.createElement("small");
        label.className = "upload-location";
        label.dataset.intent = accepted ? "success" : "info";
        label.textContent = accepted ? "Saved on the host" : "Saved only in this browser";
        return label;
      }

      function render(key, unavailable, submission, setId) {
        const files = filesFor(key);
        disabled = unavailable;
        button.disabled = disabled || files.length >= fileLimit;
        if (key === renderedKey && files === renderedFiles && disabled === renderedDisabled &&
            submission === renderedSubmission && setId === renderedSet) return;
        [renderedKey, renderedFiles, renderedDisabled, renderedSubmission, renderedSet] =
          [key, files, disabled, submission, setId];
        const accepted = submission?.outcome === "accepted";
        const names = submission?.body?.attachments?.map(file => file.filename) || submission?.upload_names || empty;
        const matching = setId && submission?.draft_files_id === setId && submission.draft_tab === window.TnextDraftAttachments.currentTab();
        const heading = group.querySelector("summary strong");
        heading.textContent = matching && submission.body ? "Awaiting host confirmation" : "Ready to attach";
        status.replaceChildren();
        if (accepted || submission?.body) {
          const staged = matching ? files.map(nameFor) : [];
          for (const filename of names) {
            const index = staged.indexOf(filename);
            if (index !== -1) {
              staged.splice(index, 1);
              continue;
            }
            const row = document.createElement("li");
            const name = document.createElement("strong");
            name.textContent = filename;
            row.append(name, locationLabel(accepted));
            status.append(row);
          }
        }
        group.hidden = !files.length;
        count.textContent = files.length + "/" + fileLimit;
        list.replaceChildren();
        for (const file of files) {
          const item = document.createElement("li");
          const thumb = document.createElement("div");
          thumb.className = "attachment-thumb";
          const preview = previewFor(file);
          if (preview) {
            const img = document.createElement("img");
            img.src = preview;
            img.alt = "";
            thumb.append(img);
          } else {
            thumb.append(fileIcon.cloneNode(true));
          }
          const copy = document.createElement("div");
          copy.className = "attachment-copy";
          const name = document.createElement("span");
          name.textContent = nameFor(file);
          const meta = document.createElement("small");
          meta.textContent = "file / " + sizeFor(file.size);
          copy.append(name, meta, locationLabel(matching && accepted));
          const remove = document.createElement("button");
          remove.type = "button";
          remove.className = "icon-button";
          remove.append(removeIcon.cloneNode(true));
          remove.setAttribute("aria-label", "Remove " + name.textContent);
          remove.disabled = disabled;
          remove.addEventListener("click", () => {
            if (beforeChange(key)) return;
            filesByKey.set(key, filesFor(key).filter(candidate => candidate !== file));
            revokePreview(file);
            showError("");
            changed(0);
            button.focus({ preventScroll: true });
          });
          item.append(thumb, copy, remove);
          list.append(item);
        }
      }

      function stage(incoming) {
        const key = currentKey();
        if (!key || disabled || form.hidden || !incoming.length) return false;
        beforeChange(key);
        const files = filesFor(key);
        const signatures = new Set(files.map(signature));
        const accepted = [];
        let total = files.reduce((size, file) => size + file.size, 0);
        let rejection = "";
        for (const file of incoming) {
          const id = signature(file);
          let reason = "";
          if (file.size > 20 * megabyte) reason = "larger than 20 MB";
          else if (signatures.has(id)) reason = "duplicate";
          else if (files.length + accepted.length >= fileLimit) reason = "limit of five files";
          else if (total + file.size > 25 * megabyte) reason = "total exceeds 25 MB";
          if (reason) {
            rejection ||= "Attachment skipped: " + nameFor(file) + " (" + reason + ").";
            continue;
          }
          accepted.push(file);
          signatures.add(id);
          total += file.size;
        }
        showError(rejection);
        if (!accepted.length) return false;
        filesByKey.set(key, [...accepted, ...files]);
        changed(accepted.length);
        return true;
      }

      function clipboardFiles(data) {
        const direct = Array.from(data?.files || []);
        const files = direct.length ? direct : Array.from(data?.items || [])
          .filter(item => item.kind === "file").map(item => item.getAsFile()).filter(Boolean);
        const extension = { "image/png": "png", "image/jpeg": "jpg", "image/gif": "gif", "image/webp": "webp",
          "image/svg+xml": "svg", "text/plain": "txt", "application/pdf": "pdf" };
        const timestamp = new Date().toISOString().slice(0, 19).replace(/[-:]/g, "").replace("T", "-");
        return files.map((file, index) => file.name ? file : new File([file],
          "clipboard-" + timestamp + (index ? "-" + (index + 1) : "") + "." + (extension[file.type] || "bin"),
          { type: file.type, lastModified: file.lastModified }));
      }

      function hasFiles(data) {
        return data && (Array.from(data.types || []).includes("Files") ||
          Array.from(data.items || []).some(item => item.kind === "file"));
      }

      button.addEventListener("click", () => input.click());
      input.addEventListener("change", () => {
        stage(Array.from(input.files || []));
        input.value = "";
      });
      form.addEventListener("paste", event => {
        if (stage(clipboardFiles(event.clipboardData))) event.preventDefault();
      });
      for (const name of ["dragenter", "dragover"]) {
        form.addEventListener(name, event => {
          if (!hasFiles(event.dataTransfer)) return;
          event.preventDefault();
          event.dataTransfer.dropEffect = disabled ? "none" : "copy";
          drop.hidden = disabled;
        });
      }
      form.addEventListener("dragleave", event => {
        if (!event.relatedTarget || !form.contains(event.relatedTarget)) drop.hidden = true;
      });
      form.addEventListener("drop", event => {
        drop.hidden = true;
        if (!hasFiles(event.dataTransfer)) return;
        event.preventDefault();
        stage(Array.from(event.dataTransfer.files || []));
      });

      function encode(file) {
        return new Promise((resolve, reject) => {
          const reader = new FileReader();
          reader.onerror = () => reject(new Error("Could not read " + nameFor(file) + "."));
          reader.onload = () => resolve({
            filename: nameFor(file), mime_type: file.type, content_base64: reader.result.split(",")[1],
          });
          reader.readAsDataURL(file);
        });
      }

      return { filesFor, render, encode, showError,
        clear(key) {
          filesFor(key).forEach(revokePreview);
          filesByKey.delete(key);
          if (key === currentKey()) showError("");
        },
        restore(key, files) { filesByKey.set(key, files); },
        resetFeedback() { drop.hidden = true; showError(""); } };
    };
  JS
end
