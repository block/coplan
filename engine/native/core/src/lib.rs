//! Document work independent of Ruby, Rails, and the browser.
//! Coordinates exposed by this crate are Unicode scalar (Ruby character) offsets.
use comrak::{
    nodes::{AstNode, NodeValue, Sourcepos},
    Arena, Options,
};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;

#[derive(Default, Deserialize)]
pub struct Request {
    #[serde(default)]
    pub source_spans: bool,
    #[serde(default)]
    pub exclude_images: bool,
    #[serde(default)]
    pub exclude_nonprose: bool,
    #[serde(default)]
    pub excluded_lines: Vec<usize>,
    #[serde(default)]
    pub html: bool,
    #[serde(default = "yes")]
    pub extract: bool,
    #[serde(default)]
    pub markdown: serde_json::Value,
}
fn yes() -> bool {
    true
}

// Ruby String#split without an argument uses these six ASCII separators.
// Rust's Unicode whitespace split also treats NBSP and em-space as separators,
// while split_ascii_whitespace omits Ruby's vertical tab.
fn first_ruby_word(value: &str) -> Option<&str> {
    value
        .split([' ', '\t', '\n', '\r', '\x0b', '\x0c'])
        .find(|word| !word.is_empty())
}

pub fn request(json: &str) -> Result<Request, String> {
    serde_json::from_str(json).map_err(|e| e.to_string())
}

/// Consecutive mapped characters share one run. Sentinels and repeated entity
/// spans have step 0; ordinary prose has step 1. No object per source character.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(from = "SerializedRun", into = "SerializedRun")]
pub struct Run {
    pub offset: usize,
    pub length: usize,
    pub source: Option<i64>,
    pub step: i64,
    pub width: i64,
    pub span_source: i64,
}

// Store one compact tuple per run, rather than repeating six field names for
// every fragment. The format is internal, versioned by the Ruby cache key.
type SerializedRun = (usize, usize, Option<i64>, i64, i64, i64);
impl From<Run> for SerializedRun {
    fn from(run: Run) -> Self {
        (
            run.offset,
            run.length,
            run.source,
            run.step,
            run.width,
            run.span_source,
        )
    }
}
impl From<SerializedRun> for Run {
    fn from(run: SerializedRun) -> Self {
        Self {
            offset: run.0,
            length: run.1,
            source: run.2,
            step: run.3,
            width: run.4,
            span_source: run.5,
        }
    }
}

#[derive(Default, Debug, Serialize, Deserialize)]
pub struct Document {
    pub text: String,
    pub html: Option<String>,
    pub runs: Vec<Run>,
    pub characters: usize,
    pub source_spans: bool,
    #[serde(skip)]
    max_sources: Vec<i64>,
}

impl Document {
    pub fn dump(&self) -> Result<String, String> {
        serde_json::to_string(self).map_err(|e| e.to_string())
    }

    pub fn restore(json: &str) -> Result<Self, String> {
        let mut document: Self = serde_json::from_str(json).map_err(|e| e.to_string())?;
        let mut offset = 0usize;
        for run in &document.runs {
            if run.offset != offset
                || run.length == 0
                || !(0..=1).contains(&run.step)
                || run.width < -1
                || run.source.is_some_and(|p| p < -1)
                || run.span_source < -1
            {
                return Err("Invalid document index".into());
            }
            offset = offset
                .checked_add(run.length)
                .ok_or("Invalid document length")?;
            let end = i64::try_from(run.length).map_err(|_| "Invalid run length")?;
            for start in [run.source.unwrap_or(-1), run.span_source] {
                start
                    .checked_add(end)
                    .and_then(|n| n.checked_add(run.width))
                    .ok_or("Invalid document position")?;
            }
        }
        if offset != document.characters || document.text.chars().count() != document.characters {
            return Err("Invalid document length".into());
        }
        document.reindex();
        Ok(document)
    }

    fn push(&mut self, ch: char, source: Option<i64>, width: i64) {
        self.text.push(ch);
        let step = if source.is_some_and(|p| p >= 0) { 1 } else { 0 };
        if let Some(run) = self.runs.last_mut() {
            if run.width == width
                && run.source.map(|p| p + run.step * run.length as i64) == source
                && (width < 0
                    || run.span_source + run.step * run.length as i64 == source.unwrap_or(-1))
            {
                run.length += 1;
                self.characters += 1;
                return;
            }
        }
        self.runs.push(Run {
            offset: self.characters,
            length: 1,
            source,
            step,
            width,
            span_source: source.unwrap_or(-1),
        });
        self.characters += 1;
    }

    pub fn position(&self, index: usize) -> Option<i64> {
        if index >= self.characters {
            return None;
        }
        let i = self
            .runs
            .partition_point(|r| r.offset <= index)
            .checked_sub(1)?;
        let r = &self.runs[i];
        r.source.map(|p| p + r.step * (index - r.offset) as i64)
    }

    pub fn positions(&self) -> Vec<Option<i64>> {
        self.runs
            .iter()
            .flat_map(|r| (0..r.length).map(move |i| r.source.map(|p| p + r.step * i as i64)))
            .collect()
    }

    pub fn spans(&self) -> Vec<(i64, i64)> {
        self.runs
            .iter()
            .flat_map(|r| {
                (0..r.length).map(move |i| {
                    if r.width < 0 {
                        (-1, -1)
                    } else {
                        let start = r.span_source + r.step * i as i64;
                        (start, start + r.width)
                    }
                })
            })
            .collect()
    }

    // Prefix maxima preserve the first output match even when source ranges
    // are reordered (for example, footnotes). Lookups take logarithmic time.
    fn reindex(&mut self) {
        let mut maximum = i64::MIN;
        self.max_sources = self
            .runs
            .iter()
            .map(|run| {
                if let Some(source) = run.source {
                    maximum = maximum.max(source + run.step * (run.length - 1) as i64);
                }
                maximum
            })
            .collect();
    }

    pub fn output_at_or_after(&self, source: i64) -> Option<usize> {
        let index = self
            .max_sources
            .partition_point(|maximum| *maximum < source);
        let run = self.runs.get(index)?;
        let first = run.source?;
        Some(
            run.offset
                + if first >= source {
                    0
                } else {
                    (source - first) as usize
                },
        )
    }

    /// Match the snapshot API's non-overlapping occurrence ordinal. Its
    /// historical fallback is zero when no later quote matches this position.
    pub fn occurrence(&self, source: i64, quote: &str) -> Option<usize> {
        let start = self.output_at_or_after(source)?;
        let byte = self.text.char_indices().nth(start).map(|(byte, _)| byte)?;
        Some(
            self.text
                .match_indices(quote)
                .position(|(offset, _)| offset >= byte)
                .unwrap_or(0),
        )
    }

    pub fn memory_bytes(&self) -> usize {
        self.text.capacity()
            + self.html.as_ref().map_or(0, String::capacity)
            + self.runs.capacity() * std::mem::size_of::<Run>()
            + self.max_sources.capacity() * std::mem::size_of::<i64>()
    }
}

/// Assemble disjoint character ranges in one pass over UTF-8. No repeated
/// searches from the start of the string, even when every edit is Unicode.
pub fn splice(
    source: &str,
    replacements: &[(usize, usize, String, String)],
) -> Result<String, String> {
    let mut chars = source
        .char_indices()
        .map(|(byte, _)| byte)
        .chain(std::iter::once(source.len()))
        .enumerate();
    let mut cursor = 0;
    let mut last_character = 0;
    let mut boundary = (0, 0);
    let mut output = String::with_capacity(source.len());
    for (from, to, text, expected) in replacements {
        if *from < last_character || to < from {
            return Err("Invalid replacement order".into());
        }
        while boundary.0 < *from {
            boundary = chars.next().ok_or("Replacement outside source")?;
        }
        let first = boundary.1;
        while boundary.0 < *to {
            boundary = chars.next().ok_or("Replacement outside source")?;
        }
        if source[first..boundary.1] != *expected {
            return Err("Replacement does not match source".into());
        }
        output.push_str(&source[cursor..first]);
        output.push_str(text);
        cursor = boundary.1;
        last_character = *to;
    }
    output.push_str(&source[cursor..]);
    Ok(output)
}

struct Source<'s> {
    text: &'s str,
    chars: Vec<usize>,
    lines: Vec<usize>,
}
impl<'s> Source<'s> {
    fn new(text: &'s str) -> Self {
        let mut chars: Vec<_> = text.char_indices().map(|(i, _)| i).collect();
        chars.push(text.len());
        let mut lines = vec![0];
        lines.extend(
            text.bytes()
                .enumerate()
                .filter_map(|(i, b)| (b == b'\n').then_some(i + 1)),
        );
        Self { text, chars, lines }
    }
    fn char_at_byte(&self, byte: usize, inclusive: bool) -> Option<usize> {
        if byte >= self.text.len() {
            return None;
        }
        match self.chars.binary_search(&byte) {
            Ok(i) => Some(i),
            Err(i) if inclusive && i > 0 && self.chars[i] - 1 == byte => Some(i - 1),
            _ => None,
        }
    }
    fn byte(&self, line: usize, column: usize) -> Option<usize> {
        self.lines
            .get(line.checked_sub(1)?)
            .and_then(|b| b.checked_add(column.checked_sub(1)?))
    }
    // GFM removes the backslash before parsing cell text. An end column
    // measured after unescaping can split a UTF-8 character. Only accept
    // the exact raw spelling and a following delimiter. At EOF Ruby can
    // decode an open-ended range, so keep the reference fallback there.
    fn escaped_cell_end(&self, pos: Sourcepos, start: usize, text: &str) -> bool {
        if pos.start.line != pos.end.line
            || !text.contains('|')
            || self.byte(pos.end.line, pos.end.column) != Some(start + text.len() - 1)
        {
            return false;
        }
        let raw = text.replace('|', "\\|");
        self.text
            .get(start..)
            .and_then(|suffix| suffix.strip_prefix(&raw))
            .is_some_and(|tail| tail.trim_start_matches([' ', '\t']).starts_with('|'))
    }
    fn bounds(&self, pos: Sourcepos, inclusive: bool) -> Result<(usize, usize), String> {
        let first = self
            .byte(pos.start.line, pos.start.column)
            .and_then(|b| self.char_at_byte(b, inclusive));
        let last = self
            .byte(pos.end.line, pos.end.column)
            .and_then(|b| self.char_at_byte(b, inclusive));
        first
            .zip(last)
            .ok_or_else(|| "unmapped_source_position".into())
    }
    fn slice(&self, first: usize, end: usize) -> &str {
        if first >= self.chars.len() || end < first {
            return "";
        }
        &self.text[self.chars[first]..self.chars[end.min(self.chars.len() - 1)]]
    }
    fn line(&self, index: usize) -> &str {
        self.lines
            .get(index)
            .map(|first| {
                &self.text[*first
                    ..self
                        .lines
                        .get(index + 1)
                        .copied()
                        .unwrap_or(self.text.len())]
            })
            .unwrap_or("")
    }
}

fn options(value: &serde_json::Value) -> Options<'static> {
    let mut o = Options::default();
    // Commonmarker defaults (Comrak's defaults differ).
    o.extension.strikethrough = true;
    o.extension.tagfilter = true;
    o.extension.table = true;
    o.extension.autolink = true;
    o.extension.tasklist = true;
    o.extension.shortcodes = true;
    o.extension.header_id_prefix = Some(String::new());
    o.render.hardbreaks = true;
    o.render.github_pre_lang = true;
    o.render.width = 80;
    o.render.escaped_char_spans = true;
    macro_rules! flags {
        ($group:ident, $($field:ident),*) => { $(if let Some(v) = value[stringify!($group)][stringify!($field)].as_bool() { o.$group.$field = v; })* };
    }
    flags!(
        extension,
        strikethrough,
        tagfilter,
        table,
        autolink,
        tasklist,
        superscript,
        footnotes,
        inline_footnotes,
        description_lists,
        multiline_block_quotes,
        math_dollars,
        math_code,
        shortcodes,
        wikilinks_title_before_pipe,
        wikilinks_title_after_pipe,
        underline,
        spoiler,
        greentext,
        subscript,
        subtext,
        alerts,
        cjk_friendly_emphasis,
        highlight
    );
    flags!(
        parse,
        smart,
        relaxed_tasklist_matching,
        relaxed_autolinks,
        leave_footnote_definitions,
        ignore_setext
    );
    flags!(
        render,
        hardbreaks,
        github_pre_lang,
        full_info_string,
        escape,
        sourcepos,
        escaped_char_spans,
        ignore_empty_links,
        gfm_quirks,
        prefer_fenced,
        tasklist_classes
    );
    if let Some(v) = value["render"]["unsafe"].as_bool() {
        o.render.r#unsafe = v;
    }
    if let Some(v) = value["render"]["width"].as_u64() {
        o.render.width = v as usize;
    }
    if let Some(v) = value["extension"].get("header_ids") {
        o.extension.header_id_prefix = v.as_str().map(String::from);
    }
    if let Some(v) = value["extension"]["front_matter_delimiter"]
        .as_str()
        .filter(|s| !s.is_empty())
    {
        o.extension.front_matter_delimiter = Some(v.into());
    }
    if let Some(v) = value["parse"]["default_info_string"].as_str() {
        o.parse.default_info_string = Some(v.into());
    }
    o
}

pub fn compile(original: &str, normalized: &str, request: &Request) -> Result<Document, String> {
    let arena = Arena::new();
    let opts = options(&request.markdown);
    let root = comrak::parse_document(&arena, normalized, &opts);
    let mut result = Document {
        source_spans: request.source_spans,
        ..Default::default()
    };
    if request.extract {
        let mut extractor = Extractor {
            source: Source::new(original),
            request,
            result: &mut result,
            footnotes: HashMap::new(),
            entities: HashMap::new(),
        };
        extractor.walk(root, 0)?;
    }
    if request.html {
        let mut html = String::new();
        comrak::format_html(root, &opts, &mut html).map_err(|e| e.to_string())?;
        result.html = Some(html);
    }
    result.reindex();
    Ok(result)
}

struct Extractor<'s, 'r> {
    source: Source<'s>,
    request: &'r Request,
    result: &'r mut Document,
    footnotes: HashMap<String, usize>,
    entities: HashMap<String, String>,
}

impl Extractor<'_, '_> {
    fn separator(&mut self, ch: char) {
        self.result.push(ch, Some(-1), -1);
    }
    fn mapped(&mut self, ch: char, pos: Option<usize>) {
        let valid = pos.is_some_and(|p| self.source.slice(p, p + 1).starts_with(ch));
        self.result
            .push(ch, pos.map(|p| p as i64), if valid { 1 } else { -1 });
    }
    fn walk<'a>(&mut self, parent: &'a AstNode<'a>, depth: usize) -> Result<(), String> {
        // Bound our stack independently of Comrak's parser. Ruby remains the
        // reference for documents beyond this native implementation's envelope.
        if depth > 256 {
            return Err("nesting_depth".into());
        }
        let mut prev_block = false;
        for child in parent.children() {
            let data = child.data.borrow();
            let value = &data.value;
            let pos = data.sourcepos;
            if matches!(value, NodeValue::Math(_))
                || matches!(value, NodeValue::CodeBlock(b) if b.info == "math")
            {
                continue;
            }
            if self.request.exclude_images && matches!(value, NodeValue::Image(_)) {
                continue;
            }
            if self.request.exclude_nonprose
                && (matches!(
                    value,
                    NodeValue::Image(_) | NodeValue::FootnoteDefinition(_)
                ) || matches!(value, NodeValue::CodeBlock(b) if first_ruby_word(&b.info) == Some("mermaid"))
                    || (matches!(value, NodeValue::Paragraph)
                        && pos.start.line == pos.end.line
                        && self.request.excluded_lines.contains(&pos.start.line)))
            {
                continue;
            }
            let block = matches!(
                value,
                NodeValue::Paragraph
                    | NodeValue::Heading(_)
                    | NodeValue::Table(_)
                    | NodeValue::TableRow(_)
                    | NodeValue::Item(_)
                    | NodeValue::BlockQuote
                    | NodeValue::Alert(_)
                    | NodeValue::List(_)
                    | NodeValue::CodeBlock(_)
            ) || (self.request.source_spans
                && matches!(value, NodeValue::HtmlBlock(_)));
            if matches!(value, NodeValue::TableCell) {
                if prev_block {
                    self.separator(' ');
                }
                prev_block = true;
            } else if block {
                if prev_block {
                    self.separator('\n');
                }
                prev_block = true;
            }
            match value {
                NodeValue::HtmlBlock(_) if self.request.source_spans => {
                    return Err("html_source_spans".into())
                }
                NodeValue::Text(text) => {
                    let position = if self.request.source_spans
                        && matches!(parent.data.borrow().value, NodeValue::Escaped)
                    {
                        parent.data.borrow().sourcepos
                    } else {
                        pos
                    };
                    let first_byte = self
                        .source
                        .byte(position.start.line, position.start.column)
                        .ok_or("source_line")?;
                    let first = self
                        .source
                        .char_at_byte(first_byte, self.request.source_spans)
                        .ok_or("source_start")?;
                    if self.request.source_spans {
                        match self.source.bounds(position, true) {
                            Ok((_, last)) => self.decoded(text, first, last)?,
                            Err(_)
                                if matches!(parent.data.borrow().value, NodeValue::TableCell)
                                    && self.source.escaped_cell_end(position, first_byte, text) =>
                            {
                                for ch in text.chars() {
                                    self.result.push(ch, Some(-1), -1);
                                }
                            }
                            Err(error) => return Err(error),
                        }
                    } else {
                        for (i, ch) in text.chars().enumerate() {
                            self.result.push(ch, Some((first + i) as i64), -1);
                        }
                    }
                }
                NodeValue::Code(code) => {
                    let (first, last) = self.source.bounds(pos, self.request.source_spans)?;
                    if self.request.source_spans {
                        let raw = self.source.slice(first, last + 1);
                        let mut chars: Vec<_> = raw.chars().enumerate().collect();
                        let left = chars.iter().take_while(|(_, ch)| *ch == '`').count();
                        let right = chars.iter().rev().take_while(|(_, ch)| *ch == '`').count();
                        chars = chars[left..chars.len().saturating_sub(right).max(left)].to_vec();
                        for (_, ch) in &mut chars {
                            if *ch == '\n' {
                                *ch = ' ';
                            }
                        }
                        if chars.first().is_some_and(|(_, ch)| *ch == ' ')
                            && chars.last().is_some_and(|(_, ch)| *ch == ' ')
                            && chars.iter().any(|(_, ch)| *ch != ' ')
                        {
                            chars.remove(0);
                            chars.pop();
                        }
                        let valid =
                            chars.iter().map(|(_, ch)| *ch).collect::<String>() == code.literal;
                        for (i, ch) in code.literal.chars().enumerate() {
                            let p = if valid {
                                Some(first + chars[i].0)
                            } else {
                                None
                            };
                            if p.is_none() {
                                self.result.push(ch, Some(-1), -1);
                            } else {
                                self.mapped(ch, p);
                            }
                        }
                    } else {
                        let ticks =
                            (last + 1 - first).saturating_sub(code.literal.chars().count()) / 2;
                        for (i, ch) in code.literal.chars().enumerate() {
                            self.result.push(ch, Some((first + ticks + i) as i64), -1);
                        }
                    }
                }
                NodeValue::CodeBlock(code) => {
                    if self.request.source_spans {
                        let mut first_line = pos.start.line - 1;
                        let opening = self
                            .source
                            .line(first_line)
                            .chars()
                            .skip(pos.start.column - 1)
                            .collect::<String>();
                        let fenced = (opening.starts_with("```") || opening.starts_with("~~~"))
                            && (!code.info.is_empty()
                                || code.literal.lines().next().unwrap_or("")
                                    != opening.trim_end_matches(['\r', '\n']));
                        if fenced {
                            first_line += 1;
                        }
                        for (i, line) in code.literal.split_inclusive('\n').enumerate() {
                            let raw = self
                                .source
                                .line(first_line + i)
                                .trim_end_matches(['\r', '\n']);
                            let body = line.trim_end_matches(['\r', '\n']);
                            let start = if raw.ends_with(body) {
                                self.source
                                    .lines
                                    .get(first_line + i)
                                    .and_then(|b| self.source.char_at_byte(*b, true))
                                    .map(|c| c + raw.chars().count() - body.chars().count())
                            } else {
                                None
                            };
                            for (j, ch) in line.chars().enumerate() {
                                if let Some(start) = start {
                                    self.mapped(ch, Some(start + j));
                                } else {
                                    self.result.push(ch, Some(-1), -1);
                                }
                            }
                        }
                    } else if let Some(b) = self.source.lines.get(pos.start.line) {
                        if let Some(first) = self.source.char_at_byte(*b, false) {
                            for (i, ch) in code.literal.chars().enumerate() {
                                self.result.push(ch, Some((first + i) as i64), -1);
                            }
                        } else if !code.literal.is_empty() {
                            return Err("code_start".into());
                        }
                    }
                }
                NodeValue::FootnoteReference(_) => {
                    if let Ok((first, last)) = self.source.bounds(pos, self.request.source_spans) {
                        let label = self
                            .source
                            .slice(first, last + 1)
                            .trim_start_matches("[^")
                            .trim_end_matches(']')
                            .to_owned();
                        let next = self.footnotes.len() + 1;
                        let n = *self.footnotes.entry(label).or_insert(next);
                        // Citation positions are sentinels but attribution
                        // spans cover the complete source citation.
                        let marker = n.to_string();
                        let length = marker.len();
                        self.result.text.push_str(&marker);
                        self.result.runs.push(Run {
                            offset: self.result.characters,
                            length,
                            source: Some(-1),
                            step: 0,
                            width: (last + 1 - first) as i64,
                            span_source: first as i64,
                        });
                        self.result.characters += length;
                    }
                }
                NodeValue::SoftBreak | NodeValue::LineBreak => {
                    let p = self
                        .source
                        .byte(pos.start.line, pos.start.column)
                        .and_then(|b| self.source.char_at_byte(b, self.request.source_spans));
                    self.mapped('\n', p);
                }
                _ => {
                    drop(data);
                    self.walk(child, depth + 1)?;
                }
            }
        }
        Ok(())
    }

    fn decoded(&mut self, text: &str, first: usize, last: usize) -> Result<(), String> {
        let raw: Vec<char> = self.source.slice(first, last + 1).chars().collect();
        let mut decoded = String::new();
        let mut spans = Vec::new();
        let mut cursor = 0;
        while cursor < raw.len() {
            let mut length = 1;
            let mut value = raw[cursor].to_string();
            if raw[cursor] == '\\' && raw.get(cursor + 1).is_some_and(char::is_ascii_punctuation) {
                length = 2;
                value = raw[cursor + 1].to_string();
            } else if raw[cursor] == '&' {
                let candidate: String = raw[cursor..(cursor + 34).min(raw.len())].iter().collect();
                static ENTITY: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
                if let Some(m) = ENTITY
                    .get_or_init(|| {
                        regex::Regex::new(
                            r"^&(?:#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[A-Za-z][A-Za-z0-9]{1,31});",
                        )
                        .unwrap()
                    })
                    .find(&candidate)
                {
                    let entity = m.as_str();
                    let expansion = self.entities.entry(entity.to_owned()).or_insert_with(|| {
                        let arena = Arena::new();
                        let root = comrak::parse_document(
                            &arena,
                            entity,
                            &options(&serde_json::Value::Null),
                        );
                        root.descendants()
                            .find_map(|n| {
                                if let NodeValue::Text(t) = &n.data.borrow().value {
                                    Some(t.to_string())
                                } else {
                                    None
                                }
                            })
                            .unwrap_or_else(|| entity.to_owned())
                    });
                    if expansion != entity {
                        length = entity.chars().count();
                        value = expansion.clone();
                    }
                }
            }
            decoded.push_str(&value);
            for _ in value.chars() {
                spans.push((first + cursor, length));
            }
            cursor += length;
        }
        let valid = decoded == text;
        for (i, ch) in text.chars().enumerate() {
            if valid {
                let (p, w) = spans[i];
                self.result.push(ch, Some(p as i64), w as i64);
            } else {
                self.result.push(ch, Some(-1), -1);
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn shifted_cell_start_inside_utf8_keeps_the_reference_fallback() {
        let source = "| a |\n|---|\n| a\\|a\\|*雪*x\\|x\\|x\\|🌱🌱 |\n";
        let request = Request {
            extract: true,
            source_spans: true,
            ..Default::default()
        };
        assert!(matches!(
            compile(source, source, &request),
            Err(reason) if reason == "unmapped_source_position"
        ));
    }

    #[test]
    fn unicode_positions_and_rendering_share_a_parse() {
        let r: Request = serde_json::from_str(r#"{"source_spans":true,"html":true}"#).unwrap();
        let d = compile("é **雪** &amp; x", "é **雪** &amp; x", &r).unwrap();
        assert_eq!(d.text, "é 雪 & x");
        assert_eq!(
            d.positions(),
            vec![
                Some(0),
                Some(1),
                Some(4),
                Some(7),
                Some(8),
                Some(13),
                Some(14)
            ]
        );
        assert_eq!(d.spans()[4], (8, 13));
        assert!(d.html.unwrap().contains("<strong>雪</strong>"));
    }
    #[test]
    fn serialized_indexes_preserve_every_position_and_span() {
        let request = Request {
            extract: true,
            source_spans: true,
            html: true,
            ..Default::default()
        };
        for source in [
            "",
            "é **雪** &amp; é",
            "` a\nb `",
            "a\n\nb",
            "| a | b |\n|---|---|\n| 雪 | é |",
        ] {
            let document = compile(source, source, &request).unwrap();
            let restored = Document::restore(&document.dump().unwrap()).unwrap();
            assert_eq!(restored.text, document.text);
            assert_eq!(restored.html, document.html);
            assert_eq!(restored.positions(), document.positions());
            assert_eq!(restored.spans(), document.spans());
            for position in 0..source.chars().count() {
                assert_eq!(
                    restored.output_at_or_after(position as i64),
                    document
                        .positions()
                        .iter()
                        .position(|p| p.is_some_and(|p| p >= position as i64))
                );
            }
        }
    }

    #[test]
    fn damaged_indexes_fail_without_panicking() {
        let document = compile(
            "snow",
            "snow",
            &Request {
                extract: true,
                ..Default::default()
            },
        )
        .unwrap();
        let original: serde_json::Value = serde_json::from_str(&document.dump().unwrap()).unwrap();
        for field in 0..6 {
            let mut value = original.clone();
            value["runs"][0][field] = serde_json::json!(u64::MAX);
            assert!(Document::restore(&value.to_string()).is_err());
        }
        assert!(Document::restore("{}").is_err());
        assert!(Document::restore("not json").is_err());
    }

    #[test]
    fn replacements_use_character_offsets_and_preserve_untouched_bytes() {
        let source = "é 👩‍💻 é 雪";
        let edits = vec![
            (2, 5, "new".into(), "👩‍💻".into()),
            (9, 10, "ice".into(), "雪".into()),
        ];
        assert_eq!(splice(source, &edits).unwrap(), "é new é ice");
        assert_eq!(splice(source, &[]).unwrap(), source);
        assert_eq!(splice("", &[(0, 0, "雪".into(), "".into())]).unwrap(), "雪");
        assert!(splice(source, &[(0, 100, "".into(), "".into())]).is_err());
        assert!(splice(source, &[(0, 1, "".into(), "wrong".into())]).is_err());
        assert!(splice(source, &[(3, 2, "".into(), "".into())]).is_err());
    }

    #[test]
    fn ordinary_text_uses_one_run() {
        let s = "文".repeat(100_000);
        let d = compile(
            &s,
            &s,
            &Request {
                extract: true,
                ..Default::default()
            },
        )
        .unwrap();
        assert_eq!(d.runs.len(), 1);
        assert_eq!(d.position(99_999), Some(99_999));
    }
}
