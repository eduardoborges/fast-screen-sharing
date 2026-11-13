(() => {
  const reducedMotion = matchMedia("(prefers-reduced-motion: reduce)").matches;
  const canObserve = "IntersectionObserver" in window;

  revealOnScroll();
  lightTagline();
  setUpMenu();
  markCurrentSection();
  setUpQuestions();
  setUpTabs();

  function revealOnScroll() {
    const elements = document.querySelectorAll(".reveal");
    if (reducedMotion || !canObserve) {
      elements.forEach((element) => element.classList.add("is-in"));
      return;
    }
    const observer = new IntersectionObserver((entries) => {
      for (const entry of entries) {
        if (!entry.isIntersecting) continue;
        entry.target.classList.add("is-in");
        observer.unobserve(entry.target);
      }
    }, { rootMargin: "0px 0px -8% 0px" });
    elements.forEach((element) => observer.observe(element));
  }

  function lightTagline() {
    const tagline = document.querySelector("[data-tagline]");
    if (!tagline) return;

    const words = tagline.textContent.trim().split(/[ \n\t]+/).map((word) => {
      const span = document.createElement("span");
      span.textContent = word;
      return span;
    });
    tagline.textContent = "";
    words.forEach((span, index) => tagline.append(span, index < words.length - 1 ? " " : ""));

    if (reducedMotion || !canObserve) {
      words.forEach((span) => span.classList.add("on"));
      return;
    }

    let queued = false;
    const update = () => {
      queued = false;
      const rect = tagline.getBoundingClientRect();
      const start = innerHeight * 0.85;
      const end = innerHeight * 0.45;
      const progress = (start - rect.top) / (start - end + rect.height);
      const lit = Math.round(Math.min(Math.max(progress, 0), 1) * words.length);
      words.forEach((span, index) => span.classList.toggle("on", index < lit));
    };
    const onScroll = () => {
      if (queued) return;
      queued = true;
      requestAnimationFrame(update);
    };

    new IntersectionObserver(([entry]) => {
      if (entry.isIntersecting) {
        addEventListener("scroll", onScroll, { passive: true });
        onScroll();
      } else {
        removeEventListener("scroll", onScroll);
      }
    }).observe(tagline);
  }

  function setUpMenu() {
    const toggle = document.querySelector("[data-menu-toggle]");
    const menu = document.getElementById("menu");
    if (!toggle || !menu) return;

    const setOpen = (open) => {
      toggle.setAttribute("aria-expanded", String(open));
      toggle.setAttribute("aria-label", open ? "Close menu" : "Open menu");
      menu.classList.toggle("is-open", open);
      document.documentElement.classList.toggle("menu-open", open);
    };
    const isOpen = () => toggle.getAttribute("aria-expanded") === "true";

    toggle.addEventListener("click", () => setOpen(!isOpen()));
    menu.addEventListener("click", (event) => {
      if (event.target.closest("a")) setOpen(false);
    });
    addEventListener("keydown", (event) => {
      if (event.key === "Escape" && isOpen()) {
        setOpen(false);
        toggle.focus();
      }
    });
    matchMedia("(min-width: 768px)").addEventListener("change", () => setOpen(false));
  }

  function markCurrentSection() {
    const links = [...document.querySelectorAll('.nav__links a[href^="#"], .menu a[href^="#"]')];
    const sections = [...new Set(links.map((link) => link.hash))]
      .map((hash) => document.querySelector(hash))
      .filter(Boolean);
    if (!canObserve || sections.length === 0) return;

    const observer = new IntersectionObserver((entries) => {
      for (const entry of entries) {
        if (!entry.isIntersecting) continue;
        for (const link of links) {
          if (link.hash === `#${entry.target.id}`) {
            link.setAttribute("aria-current", "true");
          } else {
            link.removeAttribute("aria-current");
          }
        }
      }
    }, { rootMargin: "-40% 0px -55% 0px" });
    sections.forEach((section) => observer.observe(section));
  }

  function setUpQuestions() {
    const buttons = document.querySelectorAll(".faq__question button");
    buttons.forEach((button) => {
      button.setAttribute("aria-expanded", "false");
      button.addEventListener("click", () => {
        const open = button.getAttribute("aria-expanded") === "true";
        button.setAttribute("aria-expanded", String(!open));
      });
    });
  }

  function setUpTabs() {
    document.querySelectorAll('[role="tablist"]').forEach((list) => {
      const tabs = [...list.querySelectorAll('[role="tab"]')];
      const select = (selected) => {
        for (const tab of tabs) {
          const isSelected = tab === selected;
          tab.setAttribute("aria-selected", String(isSelected));
          tab.tabIndex = isSelected ? 0 : -1;
          document.getElementById(tab.getAttribute("aria-controls")).hidden = !isSelected;
        }
      };

      list.addEventListener("click", (event) => {
        const tab = event.target.closest('[role="tab"]');
        if (tab) select(tab);
      });
      list.addEventListener("keydown", (event) => {
        const step = { ArrowRight: 1, ArrowLeft: -1 }[event.key];
        if (!step) return;
        const next = tabs[(tabs.indexOf(document.activeElement) + step + tabs.length) % tabs.length];
        select(next);
        next.focus();
      });
      select(tabs.find((tab) => tab.getAttribute("aria-selected") === "true") ?? tabs[0]);
    });
  }
})();
