// AuraWall Chromium Extension - Background Service Worker
const DEFAULT_PORT = 27182;
// 单张原图浏览器会话二进制直传体积上限（17MB 原始字节 Base64 后约 22.7MB，低于桌面端 25MB 保护阈值）
const MAX_DIRECT_BINARY_BYTES = 17 * 1024 * 1024;

const DEFAULT_SETTINGS = {
  collectorPort: DEFAULT_PORT,
  hoverEnabled: true,
  disabledHosts: [],
  directBinaryFallback: true
};

async function getSettings() {
  try {
    const stored = await chrome.storage.local.get(DEFAULT_SETTINGS);
    const rawPort = Number(stored.collectorPort);
    const collectorPort =
      Number.isInteger(rawPort) && rawPort >= 1024 && rawPort <= 65535
        ? rawPort
        : DEFAULT_PORT;
    return {
      collectorPort,
      hoverEnabled: stored.hoverEnabled !== false,
      disabledHosts: Array.isArray(stored.disabledHosts) ? stored.disabledHosts : [],
      directBinaryFallback: stored.directBinaryFallback !== false
    };
  } catch (_) {
    return { ...DEFAULT_SETTINGS };
  }
}

async function getApiBase() {
  const { collectorPort } = await getSettings();
  return `http://127.0.0.1:${collectorPort}/api/v1`;
}

// 为扩展自身（Popup 缩略图预览与后台原图直拉）自动注入防盗链 Referer，对普通网页浏览零干扰
async function ensureExtensionRefererRules() {
  if (!chrome.declarativeNetRequest?.updateDynamicRules) return;
  const extHost = chrome.runtime.id;
  const rules = [
    { id: 1001, domain: "pximg.net", referer: "https://www.pixiv.net/" },
    { id: 1002, domain: "wallhaven.cc", referer: "https://wallhaven.cc/" },
    { id: 1003, domain: "yande.re", referer: "https://yande.re/" },
    { id: 1004, domain: "konachan.com", referer: "https://konachan.com/" },
    { id: 1005, domain: "konachan.net", referer: "https://konachan.net/" },
    { id: 1006, domain: "donmai.us", referer: "https://danbooru.donmai.us/" }
  ].map((item) => ({
    id: item.id,
    priority: 1,
    action: {
      type: "modifyHeaders",
      requestHeaders: [
        { header: "Referer", operation: "set", value: item.referer }
      ]
    },
    condition: {
      initiatorDomains: [extHost],
      urlFilter: `||${item.domain}/`,
      resourceTypes: ["image", "xmlhttprequest"]
    }
  }));

  try {
    await chrome.declarativeNetRequest.updateDynamicRules({
      removeRuleIds: rules.map((r) => r.id),
      addRules: rules
    });
  } catch (_) {}
}

ensureExtensionRefererRules();

chrome.runtime.onStartup?.addListener(() => {
  ensureExtensionRefererRules();
});

chrome.runtime.onInstalled.addListener(() => {
  ensureExtensionRefererRules();
  chrome.contextMenus.removeAll(() => {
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
});

// 右键菜单点击事件
chrome.contextMenus.onClicked.addListener(async (info, tab) => {
  try {
    if (info.menuItemId === "aurawall-collect-image") {
      const targetUrl = info.srcUrl || info.linkUrl || "";
      const linkHref = info.linkUrl || "";
      const payloads = await resolveOriginalPayloads({
        targetUrl,
        linkHref,
        pageUrl: info.pageUrl || (tab && tab.url) || "",
        pageTitle: (tab && tab.title) || "",
        fetchAllPixivPages: false,
        mode: "single",
        tabId: tab?.id
      });
      await sendToAuraWall(payloads, tab?.id);
    } else if (info.menuItemId === "aurawall-collect-page") {
      const pageUrl = info.pageUrl || (tab && tab.url) || "";
      const payloads = await resolveOriginalPayloads({
        targetUrl: pageUrl,
        pageUrl,
        pageTitle: (tab && tab.title) || "",
        fetchAllPixivPages: true,
        mode: "page",
        tabId: tab?.id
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
    (async () => {
      const settings = await getSettings();
      const apiBase = `http://127.0.0.1:${settings.collectorPort}/api/v1`;
      try {
        const r = await fetch(`${apiBase}/status`);
        const data = await r.json();
        sendResponse({ online: Boolean(data?.ok), data, port: settings.collectorPort });
      } catch (_) {
        sendResponse({ online: false, port: settings.collectorPort });
      }
    })();
    return true;
  }

  if (msg.type === "AURAWALL_COLLECT_TARGET") {
    const resolvedTabId = msg.tabId ?? sender.tab?.id;
    resolveOriginalPayloads({
      targetUrl: msg.targetUrl || "",
      linkHref: msg.linkHref || "",
      pageUrl: msg.pageUrl || sender.tab?.url || "",
      pageTitle: msg.pageTitle || sender.tab?.title || "",
      altText: msg.altText || "",
      fetchAllPixivPages: Boolean(msg.fetchAllPixivPages),
      mode: msg.mode || (msg.fetchAllPixivPages ? "page" : "single"),
      tabId: resolvedTabId
    })
      .then((payloads) => sendToAuraWall(payloads, resolvedTabId))
      .then((count) => sendResponse({ ok: true, count }))
      .catch((err) => sendResponse({ ok: false, error: err.message || String(err) }));
    return true;
  }

  if (msg.type === "AURAWALL_COLLECT_BATCH_CANDIDATES") {
    const resolvedTabId = msg.tabId ?? sender.tab?.id;
    collectCandidateList(msg.candidates || [], msg.pageUrl || "", msg.pageTitle || "", resolvedTabId)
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

async function collectCandidateList(candidates, pageUrl, pageTitle, tabId) {
  if (!Array.isArray(candidates) || candidates.length === 0) {
    throw new Error("当前页面未嗅探到可采集的高清图片");
  }
  const merged = [];
  const seenUrls = new Set();

  for (const item of candidates.slice(0, 12)) {
    try {
      const payloads = await resolveOriginalPayloads({
        targetUrl: item.thumbSrc || "",
        linkHref: item.linkHref || "",
        pageUrl,
        pageTitle,
        altText: item.alt || "",
        fetchAllPixivPages: false,
        mode: "single",
        tabId
      });
      for (const p of payloads) {
        const dedupKey = p.imageUrl || p.imageBase64?.slice(0, 128);
        if (dedupKey && !seenUrls.has(dedupKey)) {
          seenUrls.add(dedupKey);
          merged.push(p);
        }
      }
    } catch (_) {}
  }

  if (merged.length === 0) {
    throw new Error("未能从当前页面候选图片中解析出有效原图");
  }
  return sendToAuraWall(merged, tabId);
}

// 核心原图解析与穿透逻辑（直接利用浏览器当前已登录会话）
async function resolveOriginalPayloads({
  targetUrl = "",
  linkHref = "",
  pageUrl = "",
  pageTitle = "",
  altText = "",
  fetchAllPixivPages = false,
  mode = "single",
  tabId = undefined
}) {
  const combined = `${linkHref} ${targetUrl} ${pageUrl}`;

  // 1. Pixiv 专项原图与多P元数据穿透
  const pixivId =
    extractPixivIllustId(linkHref) ||
    extractPixivIllustId(targetUrl) ||
    (mode === "page" || !isLikelyDifferentThumbnail(targetUrl, pixivIdFromPage(pageUrl))
      ? extractPixivIllustId(pageUrl)
      : null);

  if (pixivId && (combined.includes("pixiv.net") || combined.includes("pximg.net"))) {
    const hoveredPageIndex = extractPixivPageIndex(targetUrl);
    try {
      const metaResp = await fetch(`https://www.pixiv.net/ajax/illust/${pixivId}?lang=zh`, {
        credentials: "include",
        headers: { Accept: "application/json", "Accept-Language": "zh-CN,zh;q=0.9" }
      });
      const metaJson = await metaResp.json();
      if (!metaJson.error && metaJson.body) {
        const body = metaJson.body;
        const seenTagKeys = new Set();
        const tags = [];
        for (const t of body.tags?.tags || []) {
          if (!t?.tag || /\d+users入り$/i.test(t.tag)) continue;
          const label = (t.translation && t.translation.en ? t.translation.en : t.tag).trim();
          if (!label) continue;
          const lower = label.toLowerCase();
          if (!seenTagKeys.has(lower)) {
            seenTagKeys.add(lower);
            tags.push(label);
          }
          if (tags.length >= 14) break;
        }

        const author = body.userName || "";
        const authorId = body.userId != null ? String(body.userId) : "";
        const title = body.illustTitle || `Pixiv_${pixivId}`;
        const artPageUrl = `https://www.pixiv.net/artworks/${pixivId}`;

        if (body.pageCount > 1 && (fetchAllPixivPages || hoveredPageIndex > 0)) {
          const pagesResp = await fetch(`https://www.pixiv.net/ajax/illust/${pixivId}/pages`, {
            credentials: "include",
            headers: { Accept: "application/json" }
          });
          const pagesJson = await pagesResp.json();
          if (!pagesJson.error && Array.isArray(pagesJson.body) && pagesJson.body.length > 0) {
            if (fetchAllPixivPages) {
              return pagesJson.body.slice(0, 15).map((p, idx) => ({
                imageUrl: p.urls?.original || p.urls?.regular,
                pageUrl: artPageUrl,
                referer: "https://www.pixiv.net/",
                title: `${title}_p${idx}`,
                author,
                authorId,
                artworkId: pixivId,
                platform: "pixiv",
                tags
              }));
            }
            if (hoveredPageIndex >= 0 && pagesJson.body[hoveredPageIndex]) {
              const chosen = pagesJson.body[hoveredPageIndex];
              return [
                {
                  imageUrl: chosen.urls?.original || chosen.urls?.regular,
                  pageUrl: artPageUrl,
                  referer: "https://www.pixiv.net/",
                  title: `${title}_p${hoveredPageIndex}`,
                  author,
                  authorId,
                  artworkId: pixivId,
                  platform: "pixiv",
                  tags
                }
              ];
            }
          }
        }

        let specificOrig = upgradePximgThumbnail(targetUrl);
        if (!specificOrig || !specificOrig.includes(`/${pixivId}_p`)) {
          specificOrig = body.urls?.original || body.urls?.regular;
        }

        if (specificOrig) {
          return [
            {
              imageUrl: specificOrig,
              pageUrl: artPageUrl,
              referer: "https://www.pixiv.net/",
              title,
              author,
              authorId,
              artworkId: pixivId,
              platform: "pixiv",
              tags
            }
          ];
        }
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

  // 2. Wallhaven 专项原图穿透（API -> 已登录 Cookie 详情页 HTML 穿透 NSFW -> full/ 确定性原图回退，杜绝误下 300px 小缩略图）
  const whId =
    extractWallhavenId(linkHref) ||
    extractWallhavenId(targetUrl) ||
    (mode === "page" ? extractWallhavenId(pageUrl) : null) ||
    (!targetUrl || targetUrl === pageUrl ? extractWallhavenId(pageUrl) : null);

  if (whId && combined.includes("wallhaven.cc")) {
    const whPageUrl = `https://wallhaven.cc/w/${whId}`;
    // 2a. 尝试公开 API v1（携带浏览器会话）
    try {
      const resp = await fetch(`https://wallhaven.cc/api/v1/w/${whId}`, {
        credentials: "include"
      });
      if (resp.ok) {
        const json = await resp.json();
        if (json?.data?.path) {
          const d = json.data;
          const tags = (d.tags || []).map((t) => t.name).filter(Boolean).slice(0, 12);
          return [
            {
              imageUrl: d.path,
              pageUrl: d.url || whPageUrl,
              referer: "https://wallhaven.cc/",
              title: `Wallhaven_${whId}`,
              author: d.uploader?.username || "",
              authorId: d.uploader?.username || "",
              artworkId: whId,
              platform: "wallhaven",
              tags
            }
          ];
        }
      }
    } catch (_) {}

    // 2b. NSFW / 受限作品无 API Key 时复用浏览器已登录 Cookie 抓取详情页 HTML 提取 #wallpaper 真原图
    try {
      const htmlResp = await fetch(whPageUrl, { credentials: "include" });
      if (htmlResp.ok) {
        const html = await htmlResp.text();
        const parsed = parseWallhavenDetailHtml(html);
        if (parsed.fullImageUrl) {
          return [
            {
              imageUrl: parsed.fullImageUrl,
              pageUrl: whPageUrl,
              referer: "https://wallhaven.cc/",
              title: `Wallhaven_${whId}`,
              author: parsed.author,
              authorId: parsed.author || "",
              artworkId: whId,
              platform: "wallhaven",
              tags: parsed.tags
            }
          ];
        }
      }
    } catch (_) {}

    // 2c. 确定性构造 full 原图地址（桌面端与扩展直传均支持 .png -> .jpg -> .webp 自动探测回退）
    if (whId.length >= 2) {
      const prefix = whId.slice(0, 2);
      return [
        {
          imageUrl: `https://w.wallhaven.cc/full/${prefix}/wallhaven-${whId}.png`,
          pageUrl: whPageUrl,
          referer: "https://wallhaven.cc/",
          title: `Wallhaven_${whId}`,
          artworkId: whId,
          platform: "wallhaven",
          tags: ["Wallhaven"]
        }
      ];
    }
  }

  // 3. Danbooru 二次元原图站穿透（提取无损 file_url、画师与角色/作品 IP 标签）
  const danbooruId =
    extractDanbooruPostId(linkHref) ||
    (mode === "page" || !targetUrl || targetUrl === pageUrl ? extractDanbooruPostId(pageUrl) : null);
  if (danbooruId && combined.includes("donmai.us")) {
    try {
      const resp = await fetch(`https://danbooru.donmai.us/posts/${danbooruId}.json`, {
        credentials: "include",
        headers: { Accept: "application/json" }
      });
      if (resp.ok) {
        const post = await resp.json();
        const fileUrl = post?.file_url || post?.large_file_url;
        if (fileUrl) {
          const rawFirstArtistTag = (post.tag_string_artist || "").split(" ").filter(Boolean)[0] || "";
          const artist = (post.tag_string_artist || "").split(" ").filter(Boolean).join(", ").replace(/_/g, " ");
          const tags = [];
          for (const group of [post.tag_string_copyright, post.tag_string_character, post.tag_string_general]) {
            if (!group) continue;
            for (const tok of group.split(" ").slice(0, 4)) {
              const clean = tok.replace(/_/g, " ").trim();
              if (clean && !tags.includes(clean)) tags.push(clean);
            }
          }
          const charName = (post.tag_string_character || "").split(" ")[0]?.replace(/_/g, " ");
          const copyName = (post.tag_string_copyright || "").split(" ")[0]?.replace(/_/g, " ");
          const titleParts = [charName, copyName].filter(Boolean);
          const title = titleParts.length > 0 ? `${titleParts.join(" · ")} (#${danbooruId})` : `Danbooru_${danbooruId}`;
          return [
            {
              imageUrl: fileUrl,
              pageUrl: `https://danbooru.donmai.us/posts/${danbooruId}`,
              referer: "https://danbooru.donmai.us/",
              title,
              author: artist,
              authorId: rawFirstArtistTag,
              artworkId: danbooruId,
              platform: "web",
              tags
            }
          ];
        }
      }
    } catch (_) {}
  }

  // 4. Unsplash 压缩参数剥离还原原尺寸大图
  if (targetUrl.includes("images.unsplash.com")) {
    return [buildUnsplashPayload(targetUrl, pageUrl, altText, pageTitle)];
  }

  // 5. Twitter / X 图片自动升级 :orig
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

  // 6. Konachan / Yande.re 二次元图站原图穿透（修正域名与标题前缀区分）
  const moeInfo =
    extractMoebooruPost(linkHref) ||
    extractMoebooruPost(targetUrl) ||
    (mode === "page" || !targetUrl || targetUrl === pageUrl ? extractMoebooruPost(pageUrl) : null);
  if (moeInfo) {
    const { host, postId } = moeInfo;
    const sitePrefix = host.includes("yande.re") ? "Yandere" : "Konachan";
    try {
      const r = await fetch(`https://${host}/post.json?tags=id:${postId}`, {
        credentials: "include"
      });
      const arr = await r.json();
      const post = Array.isArray(arr) ? arr[0] : null;
      const fullUrl = post?.file_url || post?.jpeg_url;
      if (fullUrl) {
        return [
          {
            imageUrl: fullUrl,
            pageUrl: `https://${host}/post/show/${postId}`,
            referer: `https://${host}/`,
            title: `${sitePrefix}_${postId}`,
            author: post.author || "",
            authorId: post.author || "",
            artworkId: postId,
            platform: "konachan",
            tags: (post.tags || "").split(" ").filter(Boolean).slice(0, 12)
          }
        ];
      }
    } catch (_) {}
  }

  // 7. 整页提取模式（mode === "page"）：若当前并非已知单一作品详情页，自动嗅探页面内的高分辨率候选图，绝不误把 HTML 网页本身当作图片下载
  if (mode === "page") {
    if (tabId) {
      const scanned = await requestTabImageCandidates(tabId);
      if (scanned.length > 0) {
        const collected = [];
        const seen = new Set();
        for (const cand of scanned.slice(0, 12)) {
          try {
            const sub = await resolveOriginalPayloads({
              targetUrl: cand.thumbSrc || "",
              linkHref: cand.linkHref || "",
              pageUrl,
              pageTitle,
              altText: cand.alt || "",
              fetchAllPixivPages: false,
              mode: "single",
              tabId
            });
            for (const p of sub) {
              if (p.imageUrl && !seen.has(p.imageUrl)) {
                seen.add(p.imageUrl);
                collected.push(p);
              }
            }
          } catch (_) {}
        }
        if (collected.length > 0) {
          return collected;
        }
      }
    }
    throw new Error("当前页面不是单作品详情页，且未检测到可批量提取的大图");
  }

  // 8. 通用单张网页图片兜底（支持 http/https、blob: 与 data:image/，拦截 HTML 网页误入）
  if (!targetUrl) {
    throw new Error("未检测到有效的网页图片地址");
  }

  if (targetUrl.startsWith("data:image/") || targetUrl.startsWith("blob:")) {
    return [
      {
        imageUrl: targetUrl,
        pageUrl: pageUrl || "",
        referer: pageUrl || "",
        title: altText || cleanTitle(pageTitle) || "Web_Original",
        platform: "web"
      }
    ];
  }

  if (!targetUrl.startsWith("http")) {
    throw new Error("不支持的图片协议地址");
  }

  if (await isHtmlDocumentRatherThanImage(targetUrl, pageUrl)) {
    throw new Error("目标链接为网页文档而非图片原图，请悬停在具体图片上采集");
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

function buildUnsplashPayload(imgUrl, pageUrl, altText, pageTitle) {
  const u = new URL(imgUrl);
  ["w", "h", "fit", "crop", "q", "auto", "dpr"].forEach((k) => u.searchParams.delete(k));
  return {
    imageUrl: u.toString(),
    pageUrl: pageUrl || imgUrl,
    referer: "https://unsplash.com/",
    title: altText || cleanTitle(pageTitle) || "Unsplash_Original",
    platform: "unsplash",
    tags: ["Unsplash"]
  };
}

function requestTabImageCandidates(tabId) {
  return new Promise((resolve) => {
    chrome.tabs.sendMessage(
      tabId,
      { type: "AURAWALL_SCAN_PAGE_IMAGES", highResOnly: true },
      (resp) => {
        if (chrome.runtime.lastError || !resp || !Array.isArray(resp.images)) {
          resolve([]);
        } else {
          resolve(resp.images);
        }
      }
    );
  });
}

function requestTabBlobBase64(tabId, blobUrl) {
  if (!tabId) return Promise.resolve(null);
  return new Promise((resolve) => {
    chrome.tabs.sendMessage(
      tabId,
      { type: "AURAWALL_READ_BLOB_BASE64", blobUrl },
      (resp) => {
        if (chrome.runtime.lastError || !resp?.ok || !resp.dataUrl) {
          resolve(null);
        } else {
          resolve(resp.dataUrl);
        }
      }
    );
  });
}

async function isHtmlDocumentRatherThanImage(targetUrl, pageUrl) {
  try {
    const u = new URL(targetUrl);
    const pathLower = u.pathname.toLowerCase();
    if (/\.(jpe?g|png|webp|heic|heif|tiff?|bmp|avif|gif)$/i.test(pathLower)) {
      return false;
    }
    if (/\.(html?|php|aspx?|jsp)$/i.test(pathLower)) {
      return true;
    }
    const imageCdnHosts = [
      "pximg.net",
      "w.wallhaven.cc",
      "images.unsplash.com",
      "pbs.twimg.com",
      "files.yande.re",
      "konachan.com",
      "konachan.net",
      "donmai.us"
    ];
    if (imageCdnHosts.some((h) => u.hostname.includes(h))) {
      return false;
    }
    // 当目标 URL 与页面自身 URL 完全一致（或路径无扩展名）时，发轻量 HEAD 校验 Content-Type
    if (targetUrl === pageUrl || !/\.[a-z0-9]{2,5}$/i.test(pathLower)) {
      const headResp = await fetch(targetUrl, {
        method: "HEAD",
        credentials: "include"
      });
      const ct = (headResp.headers.get("content-type") || "").toLowerCase();
      if (ct && !ct.startsWith("image/") && ct.includes("text/html")) {
        return true;
      }
    }
  } catch (_) {}
  return false;
}

// 按 32KB 分块将 ArrayBuffer 安全编码为 Base64，避免大图触发调用栈溢出
function arrayBufferToBase64(buffer) {
  const bytes = new Uint8Array(buffer);
  const chunkSize = 0x8000;
  const chunks = [];
  for (let i = 0; i < bytes.length; i += chunkSize) {
    const sub = bytes.subarray(i, i + chunkSize);
    chunks.push(String.fromCharCode.apply(null, sub));
  }
  return btoa(chunks.join(""));
}

// 复用浏览器会话与缓存直接拉取原图二进制兜底（彻底解决 blob:、Cloudflare 及严格 Cookie 防盗链导致的客户端二次下载 403）
async function enrichPayloadsWithBinaryIfHelpful(payloads, tabId, settings) {
  const allowHttpDirect = settings.directBinaryFallback && payloads.length <= 3;

  const enriched = [];
  for (const item of payloads) {
    const copy = { ...item };

    if (copy.imageUrl?.startsWith("data:image/")) {
      copy.imageBase64 = copy.imageUrl;
      copy.imageUrl = copy.pageUrl || "https://local.aurawall/data-image";
      enriched.push(copy);
      continue;
    }

    if (copy.imageUrl?.startsWith("blob:")) {
      const dataUrl = await requestTabBlobBase64(tabId, copy.imageUrl);
      if (!dataUrl) {
        throw new Error("无法读取页面临时 Blob 图片数据");
      }
      copy.imageBase64 = dataUrl;
      copy.imageUrl = copy.pageUrl || "https://local.aurawall/blob-image";
      enriched.push(copy);
      continue;
    }

    if (allowHttpDirect && copy.imageUrl?.startsWith("http") && !copy.imageBase64) {
      const candidates = buildExtensionFallbackCandidates(copy.imageUrl);
      for (const candidateUrl of candidates) {
        try {
          const resp = await fetch(candidateUrl, { credentials: "include" });
          if (!resp.ok) continue;
          const ct = (resp.headers.get("content-type") || "").toLowerCase();
          if (ct && !ct.startsWith("image/") && !ct.includes("octet-stream")) continue;
          const contentLen = Number(resp.headers.get("content-length") || 0);
          if (contentLen > MAX_DIRECT_BINARY_BYTES) {
            // 超大 8K 原图保留 URL 交由桌面端流式下载，不走 JSON Base64
            copy.imageUrl = candidateUrl;
            break;
          }
          const buf = await resp.arrayBuffer();
          if (buf.byteLength >= 512 && buf.byteLength <= MAX_DIRECT_BINARY_BYTES) {
            copy.imageUrl = candidateUrl;
            copy.imageBase64 = arrayBufferToBase64(buf);
            break;
          }
        } catch (_) {}
      }
    }

    enriched.push(copy);
  }
  return enriched;
}

function buildExtensionFallbackCandidates(imageUrl) {
  const list = [imageUrl];
  if (imageUrl.includes("i.pximg.net/img-original/") || imageUrl.includes("w.wallhaven.cc/full/")) {
    const base = imageUrl.replace(/\.[a-z0-9]+$/i, "");
    for (const ext of ["png", "jpg", "webp"]) {
      const c = `${base}.${ext}`;
      if (!list.includes(c)) list.push(c);
    }
  }
  return list;
}

async function sendToAuraWall(payloads, tabId) {
  if (!payloads || payloads.length === 0) {
    throw new Error("未能解析出原图链接");
  }
  const settings = await getSettings();
  const apiBase = `http://127.0.0.1:${settings.collectorPort}/api/v1`;
  const readyPayloads = await enrichPayloadsWithBinaryIfHelpful(payloads, tabId, settings);

  let res;
  try {
    res = await fetch(`${apiBase}/collect`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ items: readyPayloads })
    });
  } catch (_) {
    throw new Error(`本地 AuraWall 未连接 (127.0.0.1:${settings.collectorPort})，请确认应用已启动且端口一致`);
  }

  if (!res.ok) {
    throw new Error(`本地服务响应异常 (${res.status})`);
  }
  notifyTabToast(tabId, `已发送 ${readyPayloads.length} 张高清原图至 AuraWall 下载入库`, false);
  return readyPayloads.length;
}

function notifyTabToast(tabId, message, isError) {
  if (!tabId) return;
  chrome.tabs.sendMessage(tabId, {
    type: "AURAWALL_SHOW_TOAST",
    message,
    isError
  }).catch(() => {});
}

function pixivIdFromPage(url) {
  return extractPixivIllustId(url);
}

function isLikelyDifferentThumbnail(targetUrl, pagePixivId) {
  if (!targetUrl || !pagePixivId) return false;
  const targetId = extractPixivIllustId(targetUrl);
  return Boolean(targetId && targetId !== pagePixivId);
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

function extractPixivPageIndex(url) {
  if (!url) return -1;
  const m = url.match(/\/\d+_p(\d+)/);
  return m ? parseInt(m[1], 10) : -1;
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
  const m2 = url.match(/th\.wallhaven\.cc\/(?:small|lg|orig)\/[a-z0-9]{2}\/([a-z0-9]{6})\.(?:jpg|jpeg|png|webp)/i);
  if (m2) return m2[1].toLowerCase();
  const m3 = url.match(/(?:wallhaven-|\/)([a-z0-9]{6})\.(?:jpg|jpeg|png|webp)/i);
  if (m3) return m3[1].toLowerCase();
  return null;
}

function parseWallhavenDetailHtml(html) {
  if (!html) return { fullImageUrl: null, tags: [], author: "" };
  let fullImageUrl = null;
  const imgTagMatch = html.match(/<img\b[^>]*\bid=["']wallpaper["'][^>]*>/i);
  if (imgTagMatch) {
    const srcMatch = imgTagMatch[0].match(/\bsrc=["']([^"']+)["']/i);
    if (srcMatch && srcMatch[1]) {
      fullImageUrl = srcMatch[1].startsWith("//") ? `https:${srcMatch[1]}` : srcMatch[1];
    }
  }

  const tags = [];
  const tagRegex = /<a\b[^>]*\bclass=["'][^"']*\btagname\b[^"']*["'][^>]*>([^<]+)<\/a>/gi;
  let tm;
  while ((tm = tagRegex.exec(html)) !== null && tags.length < 12) {
    const t = tm[1].trim();
    if (t && !tags.includes(t)) tags.push(t);
  }

  let author = "";
  const userMatch = html.match(/<a\b[^>]*\bclass=["'][^"']*\busername\b[^"']*["'][^>]*>([^<]+)<\/a>/i);
  if (userMatch && userMatch[1]) {
    author = userMatch[1].trim();
  }

  return { fullImageUrl, tags, author };
}

function extractDanbooruPostId(url) {
  if (!url || !url.includes("donmai.us")) return null;
  const m = url.match(/\/post(?:s|\/show)\/(\d+)/i);
  return m ? m[1] : null;
}

function extractMoebooruPost(url) {
  if (!url) return null;
  const m1 = url.match(/https?:\/\/(konachan\.(?:com|net)|yande\.re)\/post\/show\/(\d+)/i);
  if (m1) return { host: m1[1].toLowerCase(), postId: m1[2] };
  const m2 = url.match(/https?:\/\/(?:files\.)?(yande\.re)\/(?:image|sample|jpeg)\/[a-f0-9]+\/yande\.re(?:%20|\s|\+)(\d+)/i);
  if (m2) return { host: "yande.re", postId: m2[2] };
  const m3 = url.match(/https?:\/\/(konachan\.(?:com|net))\/(?:image|sample|jpeg)\/[a-f0-9]+\/Konachan\.com(?:%20|\s|\+|-)+(\d+)/i);
  if (m3) return { host: m3[1].toLowerCase(), postId: m3[2] };
  return null;
}

function cleanTitle(raw) {
  if (!raw) return "";
  return raw.replace(/\s*[-|–—]\s*(pixiv|wallhaven|unsplash|danbooru|konachan|yande\.re).*$/i, "").trim().slice(0, 60);
}

function filenameFromUrl(url) {
  try {
    const u = new URL(url);
    const seg = u.pathname.split("/").pop() || "Wallpaper";
    return decodeURIComponent(seg).replace(/\.[a-z0-9]+$/i, "") || "Wallpaper";
  } catch (_) {
    return "Wallpaper";
  }
}
