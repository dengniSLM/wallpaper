document.addEventListener("DOMContentLoaded", async () => {
  const statusBadge = document.getElementById("statusBadge");
  const ruleText = document.getElementById("ruleText");
  const toggleSettingsBtn = document.getElementById("toggleSettingsBtn");
  const settingsPanel = document.getElementById("settingsPanel");
  const portInput = document.getElementById("portInput");
  const savePortBtn = document.getElementById("savePortBtn");
  const directBinaryToggle = document.getElementById("directBinaryToggle");
  const hoverGlobalToggle = document.getElementById("hoverGlobalToggle");
  const toggleSiteBtn = document.getElementById("toggleSiteBtn");
  const collectPageBtn = document.getElementById("collectPageBtn");
  const imageGrid = document.getElementById("imageGrid");
  const imgCount = document.getElementById("imgCount");

  let scannedCandidates = [];
  let currentHost = "";
  let disabledHosts = [];

  function isSingleArtworkDetailUrl(url) {
    if (!url) return false;
    return (
      /pixiv\.net\/(?:[a-z]{2}\/)?artworks\/\d+/i.test(url) ||
      /pixiv\.net\/member_illust\.php\?[^#]*illust_id=\d+/i.test(url) ||
      /wallhaven\.cc\/w\/[a-z0-9]{4,8}/i.test(url) ||
      /danbooru\.donmai\.us\/post(?:s|\/show)\/\d+/i.test(url) ||
      /(?:konachan\.(?:com|net)|yande\.re)\/post\/show\/\d+/i.test(url)
    );
  }

  function refreshConnectionStatus() {
    chrome.runtime.sendMessage({ type: "AURAWALL_CHECK_STATUS" }, (resp) => {
      if (resp && resp.port) {
        portInput.value = String(resp.port);
      }
      if (resp && resp.online && resp.data?.ok) {
        statusBadge.textContent = "已连接";
        statusBadge.className = "badge online";
        ruleText.textContent = `图库 ${resp.data.wallpaperCount} 张 · ${resp.data.activeRule}`;
      } else {
        statusBadge.textContent = "未连接";
        statusBadge.className = "badge offline";
        const shownPort = resp?.port || portInput.value || 27182;
        ruleText.textContent = `未连上 127.0.0.1:${shownPort}，请启动 AuraWall 或核对端口`;
        settingsPanel.classList.remove("hidden");
        toggleSettingsBtn.classList.add("active");
      }
    });
  }

  // 1. 加载本地扩展设置与桌面端连接状态
  const stored = await chrome.storage.local.get({
    collectorPort: 27182,
    hoverEnabled: true,
    disabledHosts: [],
    directBinaryFallback: true
  });
  portInput.value = String(stored.collectorPort || 27182);
  hoverGlobalToggle.checked = stored.hoverEnabled !== false;
  directBinaryToggle.checked = stored.directBinaryFallback !== false;
  disabledHosts = Array.isArray(stored.disabledHosts) ? stored.disabledHosts : [];

  refreshConnectionStatus();

  toggleSettingsBtn.addEventListener("click", () => {
    const isHidden = settingsPanel.classList.toggle("hidden");
    toggleSettingsBtn.classList.toggle("active", !isHidden);
  });

  savePortBtn.addEventListener("click", async () => {
    const p = Number(portInput.value.trim());
    if (!Number.isInteger(p) || p < 1024 || p > 65535) {
      ruleText.textContent = "请输入 1024 ~ 65535 之间的有效端口号";
      return;
    }
    await chrome.storage.local.set({ collectorPort: p });
    savePortBtn.textContent = "已保存 ✓";
    refreshConnectionStatus();
    setTimeout(() => {
      savePortBtn.textContent = "保存重连";
    }, 1200);
  });

  directBinaryToggle.addEventListener("change", () => {
    chrome.storage.local.set({ directBinaryFallback: directBinaryToggle.checked });
  });

  hoverGlobalToggle.addEventListener("change", () => {
    chrome.storage.local.set({ hoverEnabled: hoverGlobalToggle.checked });
    updateSitePillUI();
  });

  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  if (!tab || !tab.url) return;

  try {
    const parsedTabUrl = new URL(tab.url);
    if (parsedTabUrl.protocol === "http:" || parsedTabUrl.protocol === "https:") {
      currentHost = parsedTabUrl.hostname.toLowerCase();
    }
  } catch (_) {}

  function isCurrentHostMuted() {
    if (!currentHost) return false;
    return disabledHosts.some((d) => {
      const clean = String(d || "").toLowerCase().trim();
      return clean && (currentHost === clean || currentHost.endsWith(`.${clean}`));
    });
  }

  function updateSitePillUI() {
    if (!currentHost) {
      toggleSiteBtn.disabled = true;
      toggleSiteBtn.textContent = "非网页标签";
      toggleSiteBtn.className = "site-pill";
      return;
    }
    if (!hoverGlobalToggle.checked) {
      toggleSiteBtn.disabled = true;
      toggleSiteBtn.textContent = "全局已关闭";
      toggleSiteBtn.className = "site-pill muted";
      return;
    }
    toggleSiteBtn.disabled = false;
    if (isCurrentHostMuted()) {
      toggleSiteBtn.textContent = `已在此站隐藏 · ${currentHost}`;
      toggleSiteBtn.className = "site-pill muted";
      toggleSiteBtn.title = "点击恢复在当前网站显示悬停采集按钮";
    } else {
      toggleSiteBtn.textContent = `在此站启用中 · ${currentHost}`;
      toggleSiteBtn.className = "site-pill";
      toggleSiteBtn.title = "点击在当前网站隐藏悬停采集按钮";
    }
  }

  updateSitePillUI();

  toggleSiteBtn.addEventListener("click", async () => {
    if (!currentHost) return;
    if (isCurrentHostMuted()) {
      disabledHosts = disabledHosts.filter((d) => {
        const clean = String(d || "").toLowerCase().trim();
        return !(currentHost === clean || currentHost.endsWith(`.${clean}`));
      });
    } else {
      disabledHosts = [...disabledHosts, currentHost];
    }
    await chrome.storage.local.set({ disabledHosts });
    updateSitePillUI();
  });

  const isDetailPage = isSingleArtworkDetailUrl(tab.url);

  function updatePrimaryButtonLabel() {
    if (isDetailPage) {
      collectPageBtn.disabled = false;
      collectPageBtn.textContent = "✦ 一键采集当前作品原图（支持 Pixiv 多 P）";
    } else if (scannedCandidates.length > 0) {
      const batchCount = Math.min(12, scannedCandidates.length);
      collectPageBtn.disabled = false;
      collectPageBtn.textContent = `✦ 批量采集本页精选原图 (${batchCount} 张)`;
    } else {
      collectPageBtn.disabled = true;
      collectPageBtn.textContent = "当前页面未检测到可批量采集的大图";
    }
  }

  updatePrimaryButtonLabel();

  // 2. 主按钮：作品详情页走整作穿透（含多 P），列表页/普通页走已嗅探高清候选批量穿透（杜绝误下 HTML）
  collectPageBtn.addEventListener("click", () => {
    collectPageBtn.disabled = true;
    collectPageBtn.textContent = "正在解析并发送原图...";

    const payloadMsg = isDetailPage
      ? {
          type: "AURAWALL_COLLECT_TARGET",
          targetUrl: tab.url,
          pageUrl: tab.url,
          pageTitle: tab.title,
          fetchAllPixivPages: true,
          mode: "page",
          tabId: tab.id
        }
      : {
          type: "AURAWALL_COLLECT_BATCH_CANDIDATES",
          candidates: scannedCandidates.slice(0, 12),
          pageUrl: tab.url,
          pageTitle: tab.title,
          tabId: tab.id
        };

    chrome.runtime.sendMessage(payloadMsg, (res) => {
      collectPageBtn.disabled = false;
      if (res && res.ok) {
        collectPageBtn.textContent = `✓ 已发送 ${res.count} 张原图至 AuraWall`;
      } else {
        collectPageBtn.textContent = res?.error || "提取失败";
      }
    });
  });

  function renderEmptyGrid(hintText) {
    imageGrid.textContent = "";
    const empty = document.createElement("div");
    empty.className = "empty-hint";
    empty.textContent = hintText;
    imageGrid.appendChild(empty);
  }

  // 3. 嗅探当前页面可见图片供点击单张穿透采集（全面采用安全 DOM API 杜绝 innerHTML 注入）
  chrome.tabs.sendMessage(tab.id, { type: "AURAWALL_SCAN_PAGE_IMAGES" }, (scan) => {
    if (chrome.runtime.lastError || !scan || !Array.isArray(scan.images) || scan.images.length === 0) {
      imgCount.textContent = "0 张";
      scannedCandidates = [];
      updatePrimaryButtonLabel();
      renderEmptyGrid("未嗅探到大尺寸图片（若刚安装插件请刷新一次当前网页）");
      return;
    }

    scannedCandidates = scan.images;
    imgCount.textContent = `${scan.images.length} 张`;
    updatePrimaryButtonLabel();
    imageGrid.textContent = "";

    scan.images.forEach((item) => {
      const card = document.createElement("div");
      card.className = "thumb-card";

      const img = document.createElement("img");
      img.src = item.thumbSrc;
      img.loading = "lazy";
      img.alt = item.alt || "";
      card.appendChild(img);

      if (item.width && item.height) {
        const meta = document.createElement("span");
        meta.className = "thumb-meta";
        meta.textContent = `${item.width}×${item.height}`;
        card.appendChild(meta);
      }

      const overlay = document.createElement("div");
      overlay.className = "overlay";
      overlay.textContent = "采集原图";
      card.appendChild(overlay);

      card.addEventListener("click", () => {
        overlay.style.opacity = "1";
        overlay.textContent = "发送中...";
        chrome.runtime.sendMessage(
          {
            type: "AURAWALL_COLLECT_TARGET",
            targetUrl: item.thumbSrc,
            linkHref: item.linkHref,
            pageUrl: scan.pageUrl,
            pageTitle: scan.pageTitle,
            altText: item.alt,
            mode: "single",
            tabId: tab.id
          },
          (r) => {
            overlay.textContent = r && r.ok ? "已入库 ✓" : "失败";
          }
        );
      });

      imageGrid.appendChild(card);
    });
  });
});
