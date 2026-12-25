document.addEventListener("DOMContentLoaded", async () => {
  const statusBadge = document.getElementById("statusBadge");
  const ruleText = document.getElementById("ruleText");
  const collectPageBtn = document.getElementById("collectPageBtn");
  const imageGrid = document.getElementById("imageGrid");
  const imgCount = document.getElementById("imgCount");

  // 1. 检查本地 AuraWall 连接状态
  chrome.runtime.sendMessage({ type: "AURAWALL_CHECK_STATUS" }, (resp) => {
    if (resp && resp.online && resp.data?.ok) {
      statusBadge.textContent = "已连接";
      statusBadge.className = "badge online";
      ruleText.textContent = `图库 ${resp.data.wallpaperCount} 张 · ${resp.data.activeRule}`;
    } else {
      statusBadge.textContent = "未启动";
      statusBadge.className = "badge offline";
      ruleText.textContent = "请先在 Mac 上启动 AuraWall 应用";
    }
  });

  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  if (!tab) return;

  // 2. 一键提取当前作品页全部原图
  collectPageBtn.addEventListener("click", () => {
    collectPageBtn.textContent = "正在解析原图...";
    chrome.runtime.sendMessage(
      {
        type: "AURAWALL_COLLECT_TARGET",
        targetUrl: tab.url,
        pageUrl: tab.url,
        pageTitle: tab.title,
        fetchAllPixivPages: true
      },
      (res) => {
        if (res && res.ok) {
          collectPageBtn.textContent = `✓ 已发送 ${res.count} 张原图至 AuraWall`;
        } else {
          collectPageBtn.textContent = res?.error || "提取失败";
        }
      }
    );
  });

  // 3. 嗅探当前页面可见图片供点击单张穿透采集
  chrome.tabs.sendMessage(tab.id, { type: "AURAWALL_SCAN_PAGE_IMAGES" }, (scan) => {
    if (chrome.runtime.lastError || !scan || !Array.isArray(scan.images)) {
      imgCount.textContent = "0 张";
      return;
    }
    imgCount.textContent = `${scan.images.length} 张`;
    scan.images.forEach((item) => {
      const card = document.createElement("div");
      card.className = "thumb-card";
      card.innerHTML = `
        <img src="${item.thumbSrc}" loading="lazy" />
        <div class="overlay">采集原图</div>
      `;
      card.addEventListener("click", () => {
        const overlay = card.querySelector(".overlay");
        overlay.style.opacity = "1";
        overlay.textContent = "发送中...";
        chrome.runtime.sendMessage(
          {
            type: "AURAWALL_COLLECT_TARGET",
            targetUrl: item.thumbSrc,
            linkHref: item.linkHref,
            pageUrl: scan.pageUrl,
            pageTitle: scan.pageTitle,
            altText: item.alt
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
