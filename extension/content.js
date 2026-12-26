// AuraWall Content Script - 网页大图悬停灵动采集按钮（支持透明遮罩穿透与按域名免打扰）与 Toast 通知
(() => {
  if (window.__aurawallInjected) return;
  window.__aurawallInjected = true;

  const KNOWN_ART_SITES = [
    "pixiv.net",
    "wallhaven.cc",
    "unsplash.com",
    "konachan",
    "yande.re",
    "donmai.us",
    "zerochan.net",
    "alphacoders.com",
    "pexels.com",
    "artstation.com",
    "twimg.com",
    "x.com",
    "twitter.com"
  ];

  let hoverBtn = null;
  let activeImg = null;
  let hideTimer = null;
  let moveRafId = null;
  let scrollRafId = null;

  let hoverEnabled = true;
  let disabledHosts = [];

  // 初始化与实时同步悬停防打扰设置
  function syncHoverSettings() {
    try {
      chrome.storage?.local.get(
        { hoverEnabled: true, disabledHosts: [] },
        (res) => {
          hoverEnabled = res.hoverEnabled !== false;
          disabledHosts = Array.isArray(res.disabledHosts) ? res.disabledHosts : [];
          if (!isHoverAllowedOnCurrentSite()) {
            hideHoverButtonNow();
          }
        }
      );
    } catch (_) {}
  }

  syncHoverSettings();

  try {
    chrome.storage?.onChanged.addListener((changes, area) => {
      if (area !== "local") return;
      if (changes.hoverEnabled) {
        hoverEnabled = changes.hoverEnabled.newValue !== false;
      }
      if (changes.disabledHosts) {
        disabledHosts = Array.isArray(changes.disabledHosts.newValue)
          ? changes.disabledHosts.newValue
          : [];
      }
      if (!isHoverAllowedOnCurrentSite()) {
        hideHoverButtonNow();
      }
    });
  } catch (_) {}

  function isHoverAllowedOnCurrentSite() {
    if (!hoverEnabled) return false;
    const host = (location.hostname || "").toLowerCase();
    if (!host) return true;
    return !disabledHosts.some((d) => {
      const clean = String(d || "").toLowerCase().trim();
      return clean && (host === clean || host.endsWith(`.${clean}`));
    });
  }

  function ensureHoverButton() {
    if (hoverBtn) return hoverBtn;
    const btn = document.createElement("button");
    btn.type = "button";
    btn.className = "aurawall-hover-collect-btn";
    btn.innerHTML = `<span class="aw-spark" aria-hidden="true"><svg width="14" height="14" viewBox="0 0 24 24" fill="none"><rect x="2" y="5" width="16.5" height="13.5" rx="4" stroke="currentColor" stroke-width="2"/><path d="M4.2 14.2C7.4 10.4 11.2 15.2 16.4 11.5" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/><path d="M18.6 2.2C18.9 5.1 19.7 5.9 22.6 6.2C19.7 6.5 18.9 7.3 18.6 10.2C18.3 7.3 17.5 6.5 14.6 6.2C17.5 5.9 18.3 5.1 18.6 2.2Z" fill="currentColor"/></svg></span><span class="aw-label">收进 AuraWall</span>`;
    btn.style.display = "none";

    btn.addEventListener("mouseenter", () => {
      if (hideTimer) clearTimeout(hideTimer);
    });

    btn.addEventListener("mouseleave", () => {
      scheduleHide();
    });

    btn.addEventListener("click", (e) => {
      e.preventDefault();
      e.stopPropagation();
      if (!activeImg) return;

      const targetUrl = pickBestImageSrc(activeImg);
      const linkHref = findNearestLinkHref(activeImg);

      btn.classList.add("is-loading");
      const labelEl = btn.querySelector(".aw-label");
      labelEl.textContent = "解析原图中...";

      chrome.runtime.sendMessage(
        {
          type: "AURAWALL_COLLECT_TARGET",
          targetUrl,
          linkHref,
          pageUrl: location.href,
          pageTitle: document.title,
          altText: activeImg.alt || "",
          mode: "single"
        },
        (resp) => {
          btn.classList.remove("is-loading");
          if (chrome.runtime.lastError) {
            showPageToast("插件后台连接已刷新，请重试一次", true);
            labelEl.textContent = "收进 AuraWall";
            return;
          }
          if (resp && resp.ok) {
            btn.classList.add("is-success");
            labelEl.textContent = "已发送原图 ✓";
            setTimeout(() => {
              btn.classList.remove("is-success");
              labelEl.textContent = "收进 AuraWall";
            }, 1800);
          } else {
            showPageToast(resp?.error || "连接本地 AuraWall 失败，请确认应用已打开", true);
            labelEl.textContent = "收进 AuraWall";
          }
        }
      );
    });

    document.documentElement.appendChild(btn);
    hoverBtn = btn;
    return btn;
  }

  function parseLargestSrcset(srcset) {
    if (!srcset) return "";
    const candidates = srcset
      .split(",")
      .map((entry) => {
        const parts = entry.trim().split(/\s+/);
        const url = parts[0] || "";
        const desc = parts[1] || "";
        let weight = 1;
        if (desc.endsWith("w")) weight = parseFloat(desc) || 1;
        else if (desc.endsWith("x")) weight = (parseFloat(desc) || 1) * 1000;
        return { url, weight };
      })
      .filter((c) => c.url && !c.url.startsWith("data:image/svg"));
    if (candidates.length === 0) return "";
    candidates.sort((a, b) => b.weight - a.weight);
    return candidates[0].url;
  }

  function pickBestImageSrc(img) {
    if (!img) return "";
    const lazyUrl =
      img.dataset?.original ||
      img.dataset?.full ||
      img.dataset?.large ||
      img.dataset?.src;
    if (lazyUrl && lazyUrl.startsWith("http")) {
      return lazyUrl;
    }

    const picture = img.closest("picture");
    if (picture) {
      const sources = Array.from(picture.querySelectorAll("source[srcset]"));
      for (const s of sources) {
        const best = parseLargestSrcset(s.getAttribute("srcset"));
        if (best) return best;
      }
    }

    const bestFromImgSrcset = parseLargestSrcset(img.srcset);
    if (bestFromImgSrcset) return bestFromImgSrcset;

    return img.currentSrc || img.src || lazyUrl || "";
  }

  function findNearestLinkHref(img) {
    const parentAnchor = img.closest("a[href]");
    if (parentAnchor && parentAnchor.href) return parentAnchor.href;
    const card = img.closest("figure, article, li, [data-wallpaper-id]");
    if (card) {
      const innerLink = card.querySelector(
        "a[href*='/artworks/'], a[href*='/w/'], a[href*='/posts/'], a[href*='/post/show/'], a[href*='/photos/']"
      );
      if (innerLink && innerLink.href) return innerLink.href;
    }
    return "";
  }

  function isKnownArtSite() {
    const host = (location.hostname || "").toLowerCase();
    return KNOWN_ART_SITES.some((s) => host.includes(s));
  }

  function isEligibleWallpaperImage(img) {
    if (!img || img.tagName !== "IMG") return false;
    const src = img.currentSrc || img.src || img.dataset?.src || "";
    if (!src || src.startsWith("data:image/svg") || /\.svg(?:$|\?)/i.test(src)) {
      return false;
    }
    const rect = img.getBoundingClientRect();
    const minThreshold = isKnownArtSite() ? 130 : 220;
    if (rect.width < minThreshold || rect.height < minThreshold) {
      return false;
    }
    const ratio = rect.width / Math.max(1, rect.height);
    if (ratio > 4.8 || ratio < 0.18) {
      return false;
    }
    return true;
  }

  function isPointInsideRect(x, y, rect) {
    return x >= rect.left && x <= rect.right && y >= rect.top && y <= rect.bottom;
  }

  // 穿透图站卡片上方的透明遮罩层（如 Pixiv 多图角标蒙层、Unsplash 悬停遮罩、Wallhaven thumb 蒙层）
  function resolveImageUnderPointer(e) {
    const target = e.target;
    if (!target || !(target instanceof Element)) return null;
    if (hoverBtn && hoverBtn.contains(target)) return activeImg;

    // 若鼠标正指在网页自身的独立按钮或表单输入控件上，不抢夺原网页交互
    if (target.closest("button, input, textarea, select, [contenteditable='true']")) {
      return null;
    }

    if (target.tagName === "IMG" && isEligibleWallpaperImage(target)) {
      return target;
    }

    // 使用 elementsFromPoint 穿透鼠标坐标下方的透明遮罩叠层
    const stack = document.elementsFromPoint(e.clientX, e.clientY);
    for (let i = 0; i < Math.min(stack.length, 9); i++) {
      const el = stack[i];
      if (el === hoverBtn) return activeImg;
      if (el.tagName === "IMG" && isEligibleWallpaperImage(el)) {
        return el;
      }
    }

    // 针对部分通过兄弟遮罩包裹的卡片容器回退查找内部主图
    const container = target.closest("a, figure, picture, article");
    if (container) {
      const imgs = container.querySelectorAll("img");
      for (const candidate of imgs) {
        if (!isEligibleWallpaperImage(candidate)) continue;
        const r = candidate.getBoundingClientRect();
        if (isPointInsideRect(e.clientX, e.clientY, r)) {
          return candidate;
        }
      }
    }

    return null;
  }

  function positionButtonOverImage(img) {
    const btn = ensureHoverButton();
    const rect = img.getBoundingClientRect();

    // 图片已滚出可视区域时自动隐藏悬浮按钮
    const visibleWidth = Math.min(rect.right, window.innerWidth) - Math.max(rect.left, 0);
    const visibleHeight = Math.min(rect.bottom, window.innerHeight) - Math.max(rect.top, 0);
    if (visibleWidth < 96 || visibleHeight < 48) {
      btn.style.display = "none";
      return;
    }

    const top = Math.min(rect.bottom - 38, Math.max(10, rect.top + 10));
    const left = Math.min(rect.right - 110, Math.max(10, rect.left + 10));
    btn.style.top = `${Math.round(top)}px`;
    btn.style.left = `${Math.round(left)}px`;
    btn.style.display = "inline-flex";
  }

  function hideHoverButtonNow() {
    if (hideTimer) {
      clearTimeout(hideTimer);
      hideTimer = null;
    }
    if (hoverBtn) hoverBtn.style.display = "none";
    activeImg = null;
  }

  function scheduleHide() {
    if (hideTimer) clearTimeout(hideTimer);
    hideTimer = setTimeout(() => {
      if (hoverBtn) hoverBtn.style.display = "none";
      activeImg = null;
    }, 220);
  }

  document.addEventListener(
    "mousemove",
    (e) => {
      if (!isHoverAllowedOnCurrentSite()) return;
      if (moveRafId) return;
      moveRafId = requestAnimationFrame(() => {
        moveRafId = null;
        if (hoverBtn && hoverBtn.contains(e.target)) {
          if (hideTimer) clearTimeout(hideTimer);
          return;
        }
        const matched = resolveImageUnderPointer(e);
        if (matched) {
          if (hideTimer) clearTimeout(hideTimer);
          if (activeImg !== matched || (hoverBtn && hoverBtn.style.display === "none")) {
            activeImg = matched;
            positionButtonOverImage(matched);
          }
        } else if (activeImg) {
          scheduleHide();
        }
      });
    },
    { passive: true }
  );

  function handleViewportPositionSync() {
    if (!activeImg || !hoverBtn || hoverBtn.style.display === "none") return;
    if (scrollRafId) return;
    scrollRafId = requestAnimationFrame(() => {
      scrollRafId = null;
      if (activeImg && document.contains(activeImg)) {
        positionButtonOverImage(activeImg);
      } else {
        hideHoverButtonNow();
      }
    });
  }

  window.addEventListener("scroll", handleViewportPositionSync, {
    capture: true,
    passive: true
  });
  window.addEventListener("resize", handleViewportPositionSync, { passive: true });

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

  async function readBlobUrlAsDataUrl(blobUrl) {
    const resp = await fetch(blobUrl);
    const blob = await resp.blob();
    if (blob.size > 17 * 1024 * 1024) {
      throw new Error("Blob 图片体积超出直传上限");
    }
    return new Promise((resolve, reject) => {
      const reader = new FileReader();
      reader.onloadend = () => resolve(reader.result);
      reader.onerror = () => reject(new Error("读取 Blob 失败"));
      reader.readAsDataURL(blob);
    });
  }

  function scanEligiblePageImages(highResOnly = false) {
    const minW = highResOnly ? 200 : 170;
    const minH = highResOnly ? 150 : 130;
    const seenKeys = new Set();
    const results = [];

    for (const img of document.querySelectorAll("img")) {
      const thumbSrc = pickBestImageSrc(img);
      if (!thumbSrc || thumbSrc.startsWith("data:image/svg") || /\.svg(?:$|\?)/i.test(thumbSrc)) {
        continue;
      }
      const r = img.getBoundingClientRect();
      const w = Math.max(img.naturalWidth || 0, Math.round(r.width));
      const h = Math.max(img.naturalHeight || 0, Math.round(r.height));
      if (w < minW || h < minH) continue;

      const ratio = w / Math.max(1, h);
      if (ratio > 4.6 || ratio < 0.2) continue;

      const linkHref = findNearestLinkHref(img);
      const dedupKey = `${thumbSrc}|${linkHref}`;
      if (seenKeys.has(dedupKey)) continue;
      seenKeys.add(dedupKey);

      results.push({
        thumbSrc,
        linkHref,
        alt: img.alt || "",
        width: w,
        height: h,
        area: w * h
      });
    }

    results.sort((a, b) => b.area - a.area);
    return results.slice(0, 36);
  }

  chrome.runtime.onMessage.addListener((msg, _, sendResponse) => {
    if (msg.type === "AURAWALL_SHOW_TOAST") {
      showPageToast(msg.message, msg.isError);
      return false;
    }

    if (msg.type === "AURAWALL_READ_BLOB_BASE64") {
      readBlobUrlAsDataUrl(msg.blobUrl)
        .then((dataUrl) => sendResponse({ ok: true, dataUrl }))
        .catch((err) => sendResponse({ ok: false, error: err.message }));
      return true;
    }

    if (msg.type === "AURAWALL_SCAN_PAGE_IMAGES") {
      const imgs = scanEligiblePageImages(Boolean(msg.highResOnly));
      sendResponse({
        pageUrl: location.href,
        pageTitle: document.title,
        images: imgs
      });
      return false;
    }
  });
})();
