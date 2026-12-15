//! game.html 改写：把主 SWF embed 换成本地 hook.swf（与 swf-proxy.js 一致）。
//! 匹配 `resVersion + "/Loading_xxx.swf"`，替换为 `"myt/hook.swf"`。

/// 与 `EMBED_RE = /resVersion\s*\+\s*"\/Loading_[^"]+\.swf"/` 对等的字符串查找。
pub fn rewrite_game_html(html: &str) -> Option<String> {
    let needle = "resVersion";
    let mut search_from = 0;
    while let Some(idx) = html[search_from..].find(needle) {
        let start = search_from + idx;
        let after = &html[start + needle.len()..];
        // 允许空白 + "+"
        let trimmed = after.trim_start();
        if let Some(plus) = trimmed.strip_prefix('+') {
            let rest = plus.trim_start();
            if let Some(quote) = rest.strip_prefix('"') {
                // 找 `"/Loading_...swf"` 的闭合引号
                let closing = quote.find('"')?;
                let lit = &quote[..closing];
                if lit.starts_with("/Loading_") && lit.ends_with(".swf") {
                    let mut out = String::with_capacity(html.len());
                    out.push_str(&html[..start]);
                    out.push_str("resVersion + \"myt/hook.swf\"");
                    out.push_str(&quote[closing + 1..]);
                    return Some(out);
                }
            }
        }
        search_from = start + needle.len();
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rewrites_loading_swf() {
        let html = r#"var src = resVersion + "/Loading_v2.swf";"#;
        assert_eq!(
            rewrite_game_html(html).unwrap(),
            r#"var src = resVersion + "myt/hook.swf";"#
        );
    }

    #[test]
    fn no_rewrite_without_pattern() {
        let html = r#"var src = resVersion + "/Other.swf";"#;
        assert_eq!(rewrite_game_html(html), None);
    }
}
