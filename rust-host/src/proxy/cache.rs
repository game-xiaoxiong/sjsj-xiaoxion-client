//! SWF 静态资源内存缓存 + LRU 淘汰。
//! 同版本 SWF（main.swf / sj_include.swf 等大文件）多开时 N 个窗口重复请求同一 URL，
//! 这里缓存响应，只回源一次。仅缓存 GET/HEAD 的 .swf（公开静态资源，与账号无关）。

use reqwest::header::HeaderMap;
use std::collections::HashMap;
use std::sync::Mutex;

#[derive(Clone)]
pub struct SwfCache {
    inner: std::sync::Arc<Mutex<Inner>>,
}

struct Inner {
    map: HashMap<String, (u16, HeaderMap, Vec<u8>)>,
    order: Vec<String>, // LRU：头部最新
    max_entries: usize,
    max_bytes: usize,
    bytes: usize,
}

impl SwfCache {
    pub fn new(max_entries: usize, max_bytes: usize) -> Self {
        Self {
            inner: std::sync::Arc::new(Mutex::new(Inner {
                map: HashMap::new(),
                order: Vec::new(),
                max_entries,
                max_bytes,
                bytes: 0,
            })),
        }
    }

    pub fn get(&self, url: &str) -> Option<(u16, HeaderMap, Vec<u8>)> {
        let mut g = self.inner.lock().unwrap();
        let hit = g.map.get(url)?.clone();
        // LRU：移到头部
        if let Some(pos) = g.order.iter().position(|u| u == url) {
            g.order.remove(pos);
        }
        g.order.insert(0, url.to_string());
        Some(hit)
    }

    pub fn put(&self, url: &str, resp: (u16, HeaderMap, Vec<u8>)) {
        let mut g = self.inner.lock().unwrap();
        if let Some(old) = g.map.remove(url) {
            g.bytes -= old.2.len();
            if let Some(pos) = g.order.iter().position(|u| u == url) {
                g.order.remove(pos);
            }
        }
        g.bytes += resp.2.len();
        g.order.insert(0, url.to_string());
        g.map.insert(url.to_string(), resp.clone());

        // 淘汰最久未用
        while g.order.len() > g.max_entries || g.bytes > g.max_bytes {
            let Some(oldest) = g.order.pop() else { break };
            if let Some(old) = g.map.remove(&oldest) {
                g.bytes -= old.2.len();
            }
        }
    }

    #[allow(dead_code)]
    pub fn clear(&self) {
        let mut g = self.inner.lock().unwrap();
        g.map.clear();
        g.order.clear();
        g.bytes = 0;
    }
}
