// AuraWall Chromium Extension - Background Service Worker
const AURAWALL_API = "http://127.0.0.1:27182/api/v1";

chrome.runtime.onInstalled.addListener(() => {
  chrome.contextMenus.create({
    id: "aurawall-collect-image",
    title: "✦ 采集高清原图至 AuraWall 壁纸库",
    contexts: ["image", "link"]
  });

  chrome.contextMenus.create({
    id: "aurawall-collect-page",
    title: "✦ 提取当前作品页全部原图至 AuraWall",
    contexts: ["page"]
  });
});

// 右键菜单点击事件
chrome.contextMenus.onClicked.addListener(async (info, tab) => {
  try {
    if (info.menuItemId === "aurawall-collect-image") {
      const targetUrl = info.srcUrl || info.linkUrl || info.pageUrl;
      const payloads = await resolveOriginalPayloads({
        targetUrl,
        pageUrl: info.pageUrl || (tab && tab.url) || "",
        pageTitle: (tab && tab.title) || "",
        fetchAllPixivPages: false
      });
      await sendToAuraWall(payloads, tab?.id);
    } else if (info.menuItemId === "aurawall-collect-page") {
      const pageUrl = info.pageUrl || (tab && tab.url) || "";
      const payloads = await resolveOriginalPayloads({
        targetUrl: pageUrl,
        pageUrl,
        pageTitle: (tab && tab.title) || "",
        fetchAllPixivPages: true
      });
      await sendToAuraWall(payloads, tab?.id);
    }
  } catch (err) {
    notifyTabToast(tab?.id, `采集失败：${err.message || err}`, true);
  }
});

// 接收 Content Script 或 Popup 消息
chrome.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  if (msg.type === "AURAWALL_CHECK_STATUS") {
    fetch(`${AURAWALL_API}/status`)
      .then((r) => r.json())
      .then((data) => sendResponse({ online: true, data }))
      .catch(() => sendResponse({ online: false }));
    return true;
  }

  if (msg.type === "AURAWALL_COLLECT_TARGET") {
    resolveOriginalPayloads({
      targetUrl: msg.targetUrl,
      linkHref: msg.linkHref,
      pageUrl: msg.pageUrl || sender.tab?.url || "",
      pageTitle: msg.pageTitle || sender.tab?.title || "",
      altText: msg.altText || "",
      fetchAllPixivPages: Boolean(msg.fetchAllPixivPages)
    })
      .then((payloads) => sendToAuraWall(payloads, sender.tab?.id))
      .then((count) => sendResponse({ ok: true, count }))
      .catch((err) => sendResponse({ ok: false, error: err.message || String(err) }));
    return true;
  }

  if (msg.type === "AURAWALL_DIRECT_BATCH") {
    sendToAuraWall(msg.items || [], msg.tabId)
      .then((count) => sendResponse({ ok: true, count }))
      .catch((err) => sendResponse({ ok: false, error: err.message || String(err) }));
    return true;
  }
});

// 核心原图解析与穿透逻辑（直接利用浏览器当前已登录会话）
async function resolveOriginalPayloads({
  targetUrl = "",
  linkHref = "",
  pageUrl = "",
  pageTitle = "",
  altText = "",
  fetchAllPixivPages = false
}) {
  const combined = `${linkHref} ${targetUrl} ${pageUrl}`;

  // 1. Pixiv 专项原图与多P元数据穿透
  const pixivId = extractPixivIllustId(linkHref) || extractPixivIllustId(targetUrl) || extractPixivIllustId(pageUrl);
  if (pixivId && (combined.includes("pixiv.net") || combined.includes("pximg.net"))) {
    try {
      const metaResp = await fetch(`https://www.pixiv.net/ajax/illust/${pixivId}?lang=zh`, {
        credentials: "include",
        headers: { Accept: "application/json", "Accept-Language": "zh-CN,zh;q=0.9" }
      });
      const metaJson = await metaResp.json();
      if (!metaJson.error && metaJson.body) {
        const body = metaJson.body;
        const tags = (body.tags?.tags || [])
          .filter((t) => t.tag && !/\d+users入り$/.test(t.tag))
          .map((t) => (t.translation && t.translation.en ? t.translation.en : t.tag))
          .filter(Boolean)
          .slice(0, 14);
        const author = body.userName || "";
        const title = body.illustTitle || `Pixiv_${pixivId}`;
        const artPageUrl = `https://www.pixiv.net/artworks/${pixivId}`;

        if (fetchAllPixivPages && body.pageCount > 1) {
          const pagesResp = await fetch(`https://www.pixiv.net/ajax/illust/${pixivId}/pages`, {
            credentials: "include",
            headers: { Accept: "application/json" }
          });
          const pagesJson = await pagesResp.json();
          if (!pagesJson.error && Array.isArray(pagesJson.body)) {
            return pagesJson.body.slice(0, 15).map((p, idx) => ({
              imageUrl: p.urls?.original || p.urls?.regular,
              pageUrl: artPageUrl,
              referer: "https://www.pixiv.net/",
              title: `${title}_p${idx}`,
              author,
              artworkId: pixivId,
              platform: "pixiv",
              tags
            }));
          }
        }

        // 若悬停的是多P中的特定某张缩略图（如 _p2_master1200），精准还原对应分P原图
        let specificOrig = upgradePximgThumbnail(targetUrl);
        if (!specificOrig || !specificOrig.includes(`/${pixivId}_p`)) {
          specificOrig = body.urls?.original || body.urls?.regular;
        }

        return [
          {
            imageUrl: specificOrig,
            pageUrl: artPageUrl,
            referer: "https://www.pixiv.net/",
            title,
            author,
            artworkId: pixivId,
            platform: "pixiv",
            tags
          }
        ];
      }
    } catch (_) {
      // Ajax 失败时降级使用缩略图 URL 规则逆向还原
    }

    const upgraded = upgradePximgThumbnail(targetUrl);
    if (upgraded) {
      return [
        {
          imageUrl: upgraded,
          pageUrl: `https://www.pixiv.net/artworks/${pixivId}`,
          referer: "https://www.pixiv.net/",
          title: altText || `Pixiv_${pixivId}`,
          artworkId: pixivId,
          platform: "pixiv",
          tags: ["Pixiv"]
        }
      ];
    }
  }

  // 2. Wallhaven 专项原图穿透（列表页小图直接提取满分辨率无损大图与标签）
  const whId = extractWallhavenId(linkHref) || extractWallhavenId(targetUrl) || extractWallhavenId(pageUrl);
  if (whId && combined.includes("wallhaven.cc")) {
    try {
      const resp = await fetch(`https://wallhaven.cc/api/v1/w/${whId}`);
      const json = await resp.json();
      if (json && json.data && json.data.path) {
        const d = json.data;
        const tags = (d.tags || []).map((t) => t.name).slice(0, 10);
        return [
          {
            imageUrl: d.path,
            pageUrl: d.url || `https://wallhaven.cc/w/${whId}`,
            referer: "https://wallhaven.cc/",
            title: `Wallhaven_${whId}`,
            author: d.uploader?.username || "",
            artworkId: whId,
            platform: "wallhaven",
            tags
          }
        ];
      }
    } catch (_) {}
  }

  // 3. Unsplash 压缩参数剥离还原原尺寸大图
  if (targetUrl.includes("images.unsplash.com")) {
    const u = new URL(targetUrl);
    ["w", "h", "fit", "crop", "q", "auto"].forEach((k) => u.searchParams.delete(k));
    return [
      {
        imageUrl: u.toString(),
        pageUrl: pageUrl || targetUrl,
        referer: "https://unsplash.com/",
        title: altText || cleanTitle(pageTitle) || "Unsplash_Original",
        platform: "unsplash",
        tags: ["Unsplash"]
      }
    ];
  }

  // 4. Twitter / X 图片自动升级 :orig
  if (targetUrl.includes("pbs.twimg.com/media/")) {
    const u = new URL(targetUrl);
    u.searchParams.set("name", "orig");
    return [
      {
        imageUrl: u.toString(),
        pageUrl: pageUrl || targetUrl,
        referer: "https://x.com/",
        title: altText || cleanTitle(pageTitle) || "X_Original",
        platform: "web",
        tags: ["Twitter原图"]
      }
    ];
  }

  // 5. Konachan / Yande.re 二次元图站原图穿透
  const moeMatch = (linkHref || pageUrl).match(/https?:\/\/(konachan\.(?:com|net)|yande\.re)\/post\/show\/(\d+)/i);
  if (moeMatch) {
    const host = moeMatch[1];
    const postId = moeMatch[2];
    try {
      const r = await fetch(`https://${host}/post.json?tags=id:${postId}`);
      const arr = await r.json();
      if (Array.isArray(arr) && arr[0]?.file_url) {
        return [
          {
            imageUrl: arr[0].file_url,
            pageUrl: `https://${host}/post/show/${postId}`,
            referer: `https://${host}/`,
            title: `Konachan_${postId}`,
            author: arr[0].author || "",
            artworkId: postId,
            platform: "konachan",
            tags: (arr[0].tags || "").split(" ").filter(Boolean).slice(0, 10)
          }
        ];
      }
    } catch (_) {}
  }

  // 6. 通用网页图片兜底
  if (!targetUrl || !targetUrl.startsWith("http")) {
    throw new Error("未检测到有效的网页图片地址");
  }

  return [
    {
      imageUrl: targetUrl,
      pageUrl: pageUrl || targetUrl,
      referer: pageUrl || targetUrl,
      title: altText || cleanTitle(pageTitle) || filenameFromUrl(targetUrl),
      platform: "web"
    }
  ];
}

async function sendToAuraWall(payloads, tabId) {
  if (!payloads || payloads.length === 0) {
    throw new Error("未能解析出原图链接");
  }
  let res;
  try {
    res = await fetch(`${AURAWALL_API}/collect`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ items: payloads })
    });
  } catch (_) {
    throw new Error("本地 AuraWall 未启动，请先在 Mac 上打开 AuraWall 应用");
  }

  if (!res.ok) {
    throw new Error(`本地服务响应异常 (${res.status})`);
  }
  notifyTabToast(tabId, `已发送 ${payloads.length} 张高清原图至 AuraWall 下载入库`, false);
  return payloads.length;
}

function notifyTabToast(tabId, message, isError) {
  if (!tabId) return;
  chrome.tabs.sendMessage(tabId, {
    type: "AURAWALL_SHOW_TOAST",
    message,
    isError
  }).catch(() => {});
}

function extractPixivIllustId(url) {
  if (!url) return null;
  const m1 = url.match(/artworks\/(\d+)/);
  if (m1) return m1[1];
  const m2 = url.match(/illust_id=(\d+)/);
  if (m2) return m2[1];
  const m3 = url.match(/\/(\d+)_p\d+/);
  if (m3) return m3[1];
  return null;
}

function upgradePximgThumbnail(url) {
  if (!url || !url.includes("pximg.net")) return null;
  if (url.includes("/img-original/")) return url;
  const m = url.match(/https?:\/\/i\.pximg\.net\/(?:c\/[^/]+\/)?(?:img-master|custom-thumb)\/img\/(\d{4}\/\d{2}\/\d{2}\/\d{2}\/\d{2}\/\d{2}\/\d+_p\d+)/);
  if (m) {
    return `https://i.pximg.net/img-original/img/${m[1]}.png`;
  }
  return null;
}

function extractWallhavenId(url) {
  if (!url) return null;
  const m1 = url.match(/wallhaven\.cc\/w\/([a-z0-9]{4,8})/i);
  if (m1) return m1[1].toLowerCase();
  const m2 = url.match(/(?:wallhaven-|\/)([a-z0-9]{6})\.(?:jpg|png|webp)/i);
  if (m2) return m2[1].toLowerCase();
  return null;
}

function cleanTitle(raw) {
  if (!raw) return "";
  return raw.replace(/\s*[-|–—]\s*(pixiv|wallhaven|unsplash).*$/i, "").trim().slice(0, 60);
}

function filenameFromUrl(url) {
  try {
    const u = new URL(url);
    const seg = u.pathname.split("/").pop() || "Wallpaper";
    return seg.replace(/\.[a-z0-9]+$/i, "") || "Wallpaper";
  } catch (_) {
    return "Wallpaper";
  }
}
