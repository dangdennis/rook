"use strict";

function element(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text) node.textContent = text;
  return node;
}

const mac = /Mac|iPhone|iPad/.test(navigator.platform || navigator.userAgent);

function installSearch(sidebar) {
  const triggers = Array.from(document.querySelectorAll("[data-open-search]"));
  if (!triggers.length || typeof HTMLDialogElement === "undefined") return;

  const dialog = element("dialog", "doc-search");
  dialog.setAttribute("aria-label", "Search the manual");
  const field = element("label", "search-field");
  const input = element("input");
  input.type = "search";
  input.placeholder = "Search";
  input.autocomplete = "off";
  input.spellcheck = false;
  input.setAttribute("aria-label", "Search the manual");
  const close = element("button", "search-close", "esc");
  close.type = "button";
  close.setAttribute("aria-label", "Close search");
  close.addEventListener("click", () => dialog.close());
  field.append(input, close);
  const list = element("ul");
  list.setAttribute("role", "listbox");
  const empty = element("p", "search-empty", "No matches.");
  const status = element("span", "visually-hidden");
  status.setAttribute("role", "status");
  dialog.append(field, list, empty, status);
  document.body.append(dialog);
  dialog.addEventListener("click", event => { if (event.target === dialog) dialog.close(); });

  const entries = [];
  let group = "";
  for (const node of sidebar.querySelectorAll("nav h2, nav a[data-sections]")) {
    if (!(node instanceof HTMLAnchorElement)) {
      group = node.textContent.trim();
      continue;
    }
    const page = node.textContent.trim();
    const href = node.getAttribute("href");
    entries.push({ label: page, detail: group, href, text: [page, group].join(" ").toLowerCase(), rank: 0 });
    for (const section of (node.dataset.sections || "").split("\n").filter(Boolean)) {
      entries.push({ label: section, detail: page, href: href + "#" + slug(section), text: [section, page].join(" ").toLowerCase(), rank: 1 });
    }
  }

  let active = 0;
  function links() { return Array.from(list.querySelectorAll("a")); }
  function highlight(index) {
    const all = links();
    all.forEach((link, i) => link.classList.toggle("active", i === index));
    if (all[index]) all[index].scrollIntoView({ block: "nearest" });
    active = index;
  }

  function renderResults() {
    const words = input.value.toLowerCase().trim().split(/\s+/).filter(Boolean);
    const matches = words.length
      ? entries.filter(entry => words.every(word => entry.text.includes(word)))
          .sort((a, b) => a.rank - b.rank || Number(!a.label.toLowerCase().startsWith(words[0])) - Number(!b.label.toLowerCase().startsWith(words[0])))
          .slice(0, 12)
      : [];
    const fragment = document.createDocumentFragment();
    for (const entry of matches) {
      const item = element("li");
      const link = element("a", "", entry.label);
      link.href = entry.href;
      link.append(element("span", "", entry.detail));
      link.addEventListener("click", () => dialog.close());
      item.append(link);
      fragment.append(item);
    }
    list.replaceChildren(fragment);
    empty.hidden = !words.length || matches.length > 0;
    status.textContent = words.length ? (matches.length === 1 ? "1 match" : matches.length + " matches") : "";
    highlight(0);
  }

  let opener = null;
  function open() {
    if (dialog.open) return;
    opener = document.activeElement;
    input.value = "";
    renderResults();
    dialog.showModal();
    input.focus();
  }

  for (const trigger of triggers) {
    trigger.addEventListener("click", open);
    const key = trigger.querySelector("kbd");
    if (key) key.textContent = mac ? "⌘K" : "Ctrl K";
    trigger.classList.add("ready");
  }
  input.addEventListener("input", renderResults);
  dialog.addEventListener("close", () => { if (opener instanceof HTMLElement) opener.focus(); });
  input.addEventListener("keydown", event => {
    const all = links();
    if (event.key === "ArrowDown" && all.length) {
      event.preventDefault();
      highlight(Math.min(active + 1, all.length - 1));
    } else if (event.key === "ArrowUp" && all.length) {
      event.preventDefault();
      highlight(Math.max(active - 1, 0));
    } else if (event.key === "Enter" && all[active]) {
      event.preventDefault();
      all[active].click();
    }
  });
  document.addEventListener("keydown", event => {
    const target = event.target;
    if (target instanceof HTMLElement &&
        (target.isContentEditable || target.closest("input, textarea, select, [contenteditable=true]"))) return;
    if (dialog.open || event.altKey) return;
    const slash = event.key === "/" && !event.ctrlKey && !event.metaKey;
    const commandK = event.key.toLowerCase() === "k" && (event.ctrlKey || event.metaKey);
    if (slash || commandK) {
      event.preventDefault();
      open();
    }
  });
}

function slug(title) {
  return title.toLowerCase().replace(/[^a-z0-9 ]/g, "").replace(/ /g, "-");
}

function installNavigation(sidebar) {
  const bar = document.querySelector(".topbar");
  if (!bar) return;
  const search = element("button", "topbar-button search-icon");
  search.type = "button";
  search.setAttribute("aria-label", "Search");
  search.dataset.openSearch = "";
  const toggle = element("button", "topbar-button menu-toggle");
  toggle.type = "button";
  toggle.setAttribute("aria-label", "Menu");
  toggle.setAttribute("aria-controls", sidebar.id);
  toggle.setAttribute("aria-expanded", "false");
  bar.append(search, toggle);
  function setOpen(open) {
    sidebar.classList.toggle("mobile-open", open);
    toggle.setAttribute("aria-expanded", String(open));
  }
  toggle.addEventListener("click", () => setOpen(!sidebar.classList.contains("mobile-open")));
  sidebar.addEventListener("click", event => {
    if (event.target instanceof HTMLAnchorElement) setOpen(false);
  });
  document.addEventListener("keydown", event => {
    if (event.key === "Escape" && sidebar.classList.contains("mobile-open")) {
      setOpen(false);
      toggle.focus();
    }
  });
  document.documentElement.classList.add("js-docs");
}

function installOutline() {
  const links = Array.from(document.querySelectorAll(".toc a"));
  const headings = links.map(link => document.getElementById(decodeURIComponent(link.hash.slice(1)))).filter(Boolean);
  if (!headings.length || typeof IntersectionObserver === "undefined") return;
  const visible = new Set();
  const update = () => {
    let current = headings.find(heading => visible.has(heading));
    if (!current) current = headings.filter(heading => heading.getBoundingClientRect().top < 0).pop();
    for (const link of links) {
      if (current && link.hash === "#" + current.id) link.setAttribute("aria-current", "location");
      else link.removeAttribute("aria-current");
    }
    const target = links.find(link => current && link.hash === "#" + current.id);
    marker.style.opacity = target ? "1" : "0";
    if (target) {
      const item = target.parentElement;
      marker.style.top = item.offsetTop + "px";
      marker.style.height = item.offsetHeight + "px";
    }
  };
  const marker = element("span", "rook-marker");
  marker.setAttribute("aria-hidden", "true");
  marker.style.opacity = "0";
  links[0].closest(".toc").append(marker);
  const observer = new IntersectionObserver(items => {
    for (const item of items) item.isIntersecting ? visible.add(item.target) : visible.delete(item.target);
    update();
  }, { rootMargin: "0px 0px -60% 0px" });
  headings.forEach(heading => observer.observe(heading));
}

function selectCode(code) {
  const selection = window.getSelection();
  if (!selection) return false;
  const range = document.createRange();
  range.selectNodeContents(code);
  selection.removeAllRanges();
  selection.addRange(range);
  return true;
}

function installCopy() {
  for (const frame of document.querySelectorAll(".code-frame")) {
    const code = frame.querySelector("code");
    if (!code) continue;
    const button = element("button", "copy-code");
    button.type = "button";
    button.setAttribute("aria-label", "Copy code");
    const status = element("span", "visually-hidden");
    status.setAttribute("role", "status");
    frame.append(button, status);
    let reset;
    button.addEventListener("click", async () => {
      let copied = false;
      let selected = false;
      if (navigator.clipboard && window.isSecureContext) {
        try {
          await navigator.clipboard.writeText(code.textContent);
          copied = true;
        } catch {
        }
      }
      if (!copied) {
        selected = selectCode(code);
        if (selected) {
          try { copied = document.execCommand("copy"); } catch {}
          if (copied) window.getSelection().removeAllRanges();
        }
      }
      button.classList.toggle("done", copied);
      status.textContent = copied ? "Code copied." : selected ? "Code selected. Use your device’s copy command." : "Select the code to copy it.";
      clearTimeout(reset);
      reset = setTimeout(() => { button.classList.remove("done"); status.textContent = ""; }, 1800);
    });
  }
}

const sidebar = document.querySelector(".sidebar");
if (sidebar) {
  installNavigation(sidebar);
  installSearch(sidebar);
}
installOutline();
installCopy();
