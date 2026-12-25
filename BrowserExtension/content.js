// AuraWall Content Script - 网页大图悬停灵动采集按钮与 Toast 通知
(() => {
  if (window.__aurawallInjected) return;
  window.__aurawallInjected = true;

  let hoverBtn = null;
  let activeImg = null;
  let hideTimer = null;

  function ensureHoverButton() {
    if (hoverBtn) return hoverBtn;
    const btn = document.createElement("button");
    btn.className = "aurawall-hover-collect-btn";
    btn.innerHTML = `<span class="aw-spark" aria-hidden="true"><svg width="14" height="14" viewBox="0 0 24 24" fill="none"><rect x="2" y="5" width="16.5" height="13.5" rx="4" stroke="currentColor" stroke-width="2"/><path d="M4.2 14.2C7.4 10.4 11.2 15.2 16.4 11.5" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/><path d="M18.6 2.2C18.9 5.1 19.7 5.9 22.6 6.2C19.7 6.5 18.9 7.3 18.6 10.2C18.3 7.3 17.5 6.5 14.6 6.2C17.5 5.9 18.3 5.1 18.6 2.2Z" fill="currentColor"/></svg></span><span class="aw-label">收进 AuraWall</span>`;
    btn.style.display = "none";

    btn.addEventListener("mouseenter", () => {
      if (hideTimer) clearTimeout(hideTimer);
    });

    btn.addEventListener("mouseleave", () => {
      scheduleHide();
    });

    btn.addEventListener("click", async (e) => {
      e.preventDefault();
      e.stopPropagation();
      if (!activeImg) return;

      const targetUrl = pickBestImageSrc(activeImg);
      const parentAnchor = activeImg.closest("a");
      const linkHref = parentAnchor ? parentAnchor.href : "";

      btn.classList.add("is-loading");
      btn.querySelector(".aw-label").textContent = "解析原图中...";

      chrome.runtime.sendMessage(
        {
          type: "AURAWALL_COLLECT_TARGET",
          targetUrl,
          linkHref,
          pageUrl: location.href,
          pageTitle: document.title,
          altText: activeImg.alt || ""
        },
        (resp) => {
          btn.classList.remove("is-loading");
          if (resp && resp.ok) {
            btn.classList.add("is-success");
            btn.querySelector(".aw-label").textContent = "已发送原图 ✓";
            setTimeout(() => {
              btn.classList.remove("is-success");
              btn.querySelector(".aw-label").textContent = "收进 AuraWall";
            }, 1800);
          } else {
            showPageToast(resp?.error || "连接本地 AuraWall 失败，请确认应用已打开", true);
            btn.querySelector(".aw-label").textContent = "收进 AuraWall";
          }
        }
      );
    });

    document.documentElement.appendChild(btn);
    hoverBtn = btn;
    return btn;
  }

  function pickBestImageSrc(img) {
    if (img.srcset) {
      const candidates = img.srcset
        .split(",")
        .map((s) => s.trim().split(/\s+/))
        .filter((parts) => parts[0]);
      if (candidates.length > 0) {
        return candidates[candidates.length - 1][0];
      }
    }
    return img.currentSrc || img.src || img.dataset?.src || "";
  }

  function isEligibleWallpaperImage(img) {
    if (!img || img.tagName !== "IMG") return false;
    const rect = img.getBoundingClientRect();
    const host = location.hostname;
    const isKnownArtSite =
      host.includes("pixiv.net") ||
      host.includes("wallhaven.cc") ||
      host.includes("unsplash.com") ||
      host.includes("konachan") ||
      host.includes("yande.re");

    const minThreshold = isKnownArtSite ? 135 : 220;
    return rect.width >= minThreshold && rect.height >= minThreshold;
  }

  function positionButtonOverImage(img) {
    const btn = ensureHoverButton();
    const rect = img.getBoundingClientRect();
    btn.style.top = `${window.scrollY + rect.top + 10}px`;
    btn.style.left = `${window.scrollX + rect.left + 10}px`;
    btn.style.display = "inline-flex";
  }

  function scheduleHide() {
    if (hideTimer) clearTimeout(hideTimer);
    hideTimer = setTimeout(() => {
      if (hoverBtn) hoverBtn.style.display = "none";
      activeImg = null;
    }, 240);
  }

  document.addEventListener(
    "mouseover",
    (e) => {
      const target = e.target;
      if (target && target.tagName === "IMG" && isEligibleWallpaperImage(target)) {
        if (hideTimer) clearTimeout(hideTimer);
        activeImg = target;
        positionButtonOverImage(target);
      } else if (
        location.hostname.includes("wallhaven.cc") &&
        target.closest &&
        target.closest("figure.thumb")
      ) {
        const fig = target.closest("figure.thumb");
        const img = fig.querySelector("img");
        if (img && isEligibleWallpaperImage(img)) {
          if (hideTimer) clearTimeout(hideTimer);
          activeImg = img;
          positionButtonOverImage(img);
        }
      }
    },
    { passive: true }
  );

  document.addEventListener(
    "mouseout",
    (e) => {
      if (e.target === activeImg) {
        scheduleHide();
      }
    },
    { passive: true }
  );

  function showPageToast(text, isError = false) {
    const toast = document.createElement("div");
    toast.className = `aurawall-page-toast ${isError ? "is-error" : ""}`;
    toast.textContent = `✦ ${text}`;
    document.documentElement.appendChild(toast);
    requestAnimationFrame(() => toast.classList.add("visible"));
    setTimeout(() => {
      toast.classList.remove("visible");
      setTimeout(() => toast.remove(), 300);
    }, 2600);
  }

  chrome.runtime.onMessage.addListener((msg, _, sendResponse) => {
    if (msg.type === "AURAWALL_SHOW_TOAST") {
      showPageToast(msg.message, msg.isError);
    } else if (msg.type === "AURAWALL_SCAN_PAGE_IMAGES") {
      const imgs = Array.from(document.querySelectorAll("img"))
        .filter((img) => {
          const r = img.getBoundingClientRect();
          const w = Math.max(img.naturalWidth || 0, r.width);
          const h = Math.max(img.naturalHeight || 0, r.height);
          return w >= 180 && h >= 140;
        })
        .slice(0, 24)
        .map((img) => {
          const a = img.closest("a");
          return {
            thumbSrc: pickBestImageSrc(img),
            linkHref: a ? a.href : "",
            alt: img.alt || "",
            width: img.naturalWidth || Math.round(img.width),
            height: img.naturalHeight || Math.round(img.height)
          };
        });
      sendResponse({
        pageUrl: location.href,
        pageTitle: document.title,
        images: imgs
      });
    }
  });
})();
