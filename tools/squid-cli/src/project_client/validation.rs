use super::{Diagnostic, Fields, JsonValue};

pub(super) fn natural(value: Option<&JsonValue>) -> Option<u64> {
    value?.as_u64().filter(|n| *n <= (1 << 53) - 1)
}

pub(super) fn build_stats(stats: Option<&JsonValue>) -> Result<(), String> {
    fn check_fuel(value: &JsonValue) -> Result<(), String> {
        match value {
            JsonValue::Object(fields) => {
                for (key, value) in fields {
                    if matches!(key.as_str(), "const_steps" | "remaining_steps") {
                        return Err("source fuel is unsupported by the project protocol".into());
                    }
                    check_fuel(value)?;
                }
            }
            JsonValue::Array(items) => {
                for item in items {
                    check_fuel(item)?;
                }
            }
            _ => {}
        }
        Ok(())
    }

    let stats = stats
        .filter(|s| s.as_object().is_some())
        .ok_or("invalid build stats")?;
    check_fuel(stats)?;
    for field in [
        "sourceBytes",
        "freshModules",
        "cachedModules",
        "emittedFunctions",
    ] {
        natural(stats.get(field)).ok_or_else(|| format!("invalid stats {field}"))?;
    }
    for field in ["frontend", "phaseProfile"] {
        stats
            .get(field)
            .and_then(JsonValue::as_object)
            .ok_or_else(|| format!("invalid stats {field}"))?;
    }
    if let Some(load) = stats.get("sourceLoad") {
        for field in ["sourceReads", "reusedSyntaxModules"] {
            natural(load.get(field)).ok_or_else(|| format!("invalid sourceLoad {field}"))?;
        }
    }
    Ok(())
}

fn ordered(value: &JsonValue) -> bool {
    matches!((natural(value.get("start")), natural(value.get("end"))),
             (Some(start), Some(end)) if start <= end)
}

fn location(value: &mut JsonValue) -> bool {
    let JsonValue::Object(fields) = value else {
        return false;
    };
    fields.retain(|key, _| {
        matches!(
            key.as_str(),
            "kind" | "filename" | "start" | "end" | "offset_encoding"
        )
    });
    value
        .get("filename")
        .and_then(JsonValue::as_str)
        .is_some_and(|s| !s.is_empty() && !s.contains('\0'))
        && value.get("offset_encoding").and_then(JsonValue::as_str) == Some("utf8_bytes")
        && ordered(value)
}

pub(super) fn diagnostic(raw: &JsonValue) -> Result<Diagnostic, String> {
    let mut diagnostic = Diagnostic::from_json(raw)?;
    if raw.get("offset_encoding").and_then(JsonValue::as_str) != Some("utf8_bytes") || !ordered(raw)
    {
        return Err("invalid diagnostic offsets".into());
    }
    let JsonValue::Object(fields) = &mut diagnostic.raw else {
        unreachable!()
    };
    if let Some(utf16) = fields.get("utf16")
        && *utf16 != JsonValue::Null
        && !ordered(utf16)
    {
        return Err("invalid diagnostic UTF-16 offsets".into());
    }
    if let Some(related) = fields.get_mut("related")
        && *related != JsonValue::Null
    {
        if !location(related) {
            return Err("invalid related diagnostic location".into());
        }
        if let JsonValue::Object(fields) = related {
            fields.remove("kind");
        }
    }
    if let Some(origins) = fields.get_mut("origins") {
        let JsonValue::Array(origins) = origins else {
            return Err("invalid generated origins".into());
        };
        if origins.len() > 8
            || origins.iter_mut().any(|origin| {
                !matches!(
                    origin.get("kind").and_then(JsonValue::as_str),
                    Some("quote" | "generator" | "splice" | "invocation")
                ) || !location(origin)
            })
        {
            return Err("invalid generated origins".into());
        }
    }
    for name in ["hole", "explanation", "contexts", "blame"] {
        fields.remove(name);
    }
    if let Some(details) = raw.get("details").filter(|d| **d != JsonValue::Null) {
        if diagnostic.code == "typed_hole" {
            typed_hole(details.get("hole"))?;
        }
        if let Some(explanation) = details.get("explanation") {
            dispatch_explanation(explanation)?;
        }
        if let Some(contexts) = details.get("contexts") {
            if !contexts.as_array().is_some_and(|items| {
                items.len() <= 2
                    && items.iter().all(|item| {
                        matches!(
                            item.get("kind").and_then(JsonValue::as_str),
                            Some("callee" | "argument" | "left_operand" | "right_operand")
                        ) && item.get("span").is_some_and(ordered)
                    })
            }) {
                return Err("invalid diagnostic contexts".into());
            }
        }
        if details.get("origin_kind").is_some() || details.get("subject_end").is_some() {
            if matches!(
                details
                    .get("origin_kind")
                    .and_then(JsonValue::as_str)
                    .unwrap_or(""),
                "" | "moved" | "borrowed" | "aliased" | "parameter"
            ) && [
                "origin_start",
                "origin_end",
                "subject_start",
                "subject_end",
                "holder_start",
                "holder_end",
            ]
            .into_iter()
            .any(|key| {
                details
                    .get(key)
                    .is_some_and(|v| *v != JsonValue::Null && natural(Some(v)).is_none())
            }) {
                return Err("invalid diagnostic blame offsets".into());
            }
        }
    }
    Ok(diagnostic)
}

pub(super) fn completion(
    reply: &mut JsonValue,
    request: &Fields,
    source: Option<&str>,
) -> Result<(), String> {
    let fail = "invalid completion reply";
    if ["snapshot", "filename", "position"]
        .into_iter()
        .any(|key| reply.get(key) != request.get(key))
        || reply.to_json().len() > 256 * 1024
    {
        return Err(fail.into());
    }
    let position = uint(request.get("position")).ok_or(fail)?;
    let success = reply
        .get("success")
        .and_then(JsonValue::as_bool)
        .ok_or(fail)?;
    let diagnostics = bounded_array(reply.get("diagnostics"), 16).ok_or(fail)?;
    let offset = |value| uint(value).filter(|n| source.is_none_or(|s| s.is_char_boundary(*n)));
    let mut validated = Vec::with_capacity(diagnostics.len());
    for diagnostic_value in diagnostics {
        let diag = diagnostic(diagnostic_value)?;
        if diag.message.len() > 1024
            || reply.get("filename").and_then(JsonValue::as_str) == Some(&diag.filename)
                && [
                    offset(diagnostic_value.get("start")),
                    offset(diagnostic_value.get("end")),
                ]
                .contains(&None)
        {
            return Err(fail.into());
        }
        validated.push(diag);
    }
    if success {
        let range = reply.get("replace").ok_or(fail)?;
        let start = offset(range.get("start")).ok_or(fail)?;
        let end = offset(range.get("end")).ok_or(fail)?;
        if start > position
            || end < position
            || reply
                .get("truncated")
                .and_then(JsonValue::as_bool)
                .is_none()
        {
            return Err(fail.into());
        }
        for item in bounded_array(reply.get("items"), 128).ok_or(fail)? {
            if item.as_object().is_none_or(|fields| fields.len() != 5)
                || !matches!(
                    item.get("kind").and_then(JsonValue::as_str),
                    Some(
                        "value"
                            | "function"
                            | "type"
                            | "constructor"
                            | "field"
                            | "member"
                            | "module"
                    )
                )
                || !matches!(
                    item.get("match").and_then(JsonValue::as_str),
                    Some("exact" | "compatible" | "unknown" | "incompatible")
                )
                || !item.get("detail").is_some_and(|v| {
                    *v == JsonValue::Null || v.as_str().is_some_and(|s| s.len() <= 1024)
                })
                || ["label", "insertText"].into_iter().any(|key| {
                    item.get(key)
                        .and_then(JsonValue::as_str)
                        .is_none_or(|s| s.is_empty() || s.len() > 256 || s.contains('\0'))
                })
            {
                return Err("invalid completion item".into());
            }
        }
        if reply.get("context") != Some(&JsonValue::Null) {
            typed_hole(reply.get("context"))?;
        }
    } else if !matches!(validated.as_slice(), [diag] if diag.stage == "complete"
            && matches!(diag.code.as_str(), "invalid_completion" | "invalid_position" | "missing_source"
                        | "source_limit" | "duplicate_source" | "completion_failed"))
        || ["replace", "context", "items", "truncated"]
            .into_iter()
            .any(|key| reply.get(key).is_some())
    {
        return Err("invalid failed completion reply".into());
    }
    if let JsonValue::Object(fields) = reply {
        fields.insert(
            "diagnostics".into(),
            JsonValue::Array(validated.into_iter().map(|d| d.raw).collect()),
        );
    }
    Ok(())
}

fn uint(value: Option<&JsonValue>) -> Option<usize> {
    Some(u32::try_from(natural(value)?).ok()? as usize)
}

fn bounded_array(value: Option<&JsonValue>, max: usize) -> Option<&[JsonValue]> {
    value?.as_array().filter(|a| a.len() <= max)
}

fn typed_hole(value: Option<&JsonValue>) -> Result<(), String> {
    const NODE_KINDS: &str = "truncated absent unit boolean u32 f32 never variable function product record nominal projection array list cursor type_constructor resolver provider state_provider effects operation row_variable row_parameter";
    const PREDICATES: &str = "arithmetic ordered equality integer field writable_field dispatch result_dispatch monad_factory resolver_dispatch resolver_shape effect_operation effect_handler receiver update type_rep effect_rep type_head collection record_merge task_receive type_eq contract";
    fn validate(hole: &JsonValue) -> Option<()> {
        let nodes = bounded_array(hole.get("nodes"), 1025)?;
        let edges = bounded_array(hole.get("edges"), 4096)?;
        let scope = bounded_array(hole.get("scope"), 32)?;
        let requirements = bounded_array(hole.get("requirements"), 64)?;
        let node_ref = |v: Option<&JsonValue>, nullable| match v {
            Some(JsonValue::Null) if nullable => Some(None),
            _ => uint(v).filter(|id| *id < nodes.len()).map(Some),
        };
        let span = |v: Option<&JsonValue>, bound| {
            let v = v?;
            let start = uint(v.get("start"))?;
            let end = start.checked_add(uint(v.get("len"))?)?;
            (end <= bound).then_some(start..end)
        };
        let mut bytes = 0usize;
        let mut text = |value: Option<&JsonValue>, nullable: bool| {
            let value = value?;
            if !nullable || *value != JsonValue::Null {
                bytes += value.as_str()?.len();
            }
            (bytes <= 16384).then_some(())
        };
        let kind = |v: &JsonValue, kinds: &str| {
            let name = v.get("kind")?.as_str()?;
            kinds
                .split_ascii_whitespace()
                .any(|k| k == name)
                .then_some(())
        };

        node_ref(hole.get("expected"), false)?;
        hole.get("truncated")?.as_bool()?;
        span(hole.get("enclosing"), requirements.len())?;
        let mut targets = Vec::with_capacity(edges.len());
        for edge in edges {
            text(edge.get("name"), true)?;
            targets.push(node_ref(edge.get("type"), false)??);
        }
        let mut owners = vec![false; edges.len()];
        let mut graph = Vec::with_capacity(nodes.len());
        for node in nodes {
            kind(node, NODE_KINDS)?;
            text(node.get("name"), true)?;
            let identity = node.get("identity")?;
            if *identity != JsonValue::Null {
                uint(identity.get("unit"))?;
                uint(identity.get("decl"))?;
            }
            let variable = node.get("variable")?;
            if *variable != JsonValue::Null {
                uint(Some(variable))?;
            }
            let range = span(node.get("children"), edges.len())?;
            for used in &mut owners[range.clone()] {
                if std::mem::replace(used, true) {
                    return None;
                }
            }
            graph.push((range, node_ref(node.get("effects"), true)?));
        }
        for binding in scope {
            text(binding.get("name"), false)?;
            node_ref(binding.get("type"), false)?;
            span(binding.get("requirements"), requirements.len())?;
        }
        for req in requirements {
            kind(req, PREDICATES)?;
            text(req.get("name"), true)?;
            node_ref(req.get("subject"), false)?;
            for field in ["argument", "result", "signature"] {
                node_ref(req.get(field), true)?;
            }
            req.get("explicit")?.as_bool()?;
        }
        let mut color = vec![0; nodes.len()];
        let mut stack = Vec::new();
        for root in 0..nodes.len() {
            stack.push((root, false));
            while let Some((id, exit)) = stack.pop() {
                if exit {
                    color[id] = 2;
                    continue;
                }
                match color[id] {
                    1 => return None,
                    2 => continue,
                    _ => {}
                }
                color[id] = 1;
                stack.push((id, true));
                let (range, effects) = &graph[id];
                stack.extend(
                    targets[range.clone()]
                        .iter()
                        .chain(effects)
                        .map(|child| (*child, false)),
                );
            }
        }
        Some(())
    }
    value
        .and_then(validate)
        .ok_or_else(|| "invalid typed-hole graph".into())
}

fn dispatch_explanation(explanation: &JsonValue) -> Result<(), String> {
    fn validate(explanation: &JsonValue) -> Option<()> {
        let text = |value: &JsonValue, key| {
            let value = value.get(key)?;
            (*value == JsonValue::Null || value.as_str().is_some_and(|s| s.len() <= 256))
                .then_some(())
        };
        let outcome = |item: &JsonValue| match item.get("outcome")?.as_str()? {
            "head_mismatch"
            | "requires_evidence"
            | "incompatible_type"
            | "incompatible_effect"
            | "selected"
            | "overlap"
            | "limit"
            | "unknown_operand"
            | "no_member"
            | "incompatible"
            | "unsupported_scalar"
            | "result_mismatch" => Some(()),
            _ => None,
        };
        let range = |value: &JsonValue| {
            (uint(value.get("start"))? <= uint(value.get("end"))?).then_some(())
        };
        text(explanation, "operation")?;
        text(explanation, "member")?;
        explanation.get("truncated")?.as_bool()?;
        let mut bounded = false;
        for candidate in bounded_array(explanation.get("candidates"), 4)? {
            match candidate.get("side")?.as_str()? {
                "implementation" => bounded = true,
                "left" | "builtin" | "right" | "destination" | "receiver" => {}
                _ => return None,
            }
            text(candidate, "operand")?;
            outcome(candidate)?;
            if let Some(origin) = candidate.get("origin").filter(|o| **o != JsonValue::Null) {
                text(origin, "name")?;
                text(origin, "path")?;
                let span = origin.get("span")?;
                if *span != JsonValue::Null {
                    range(span)?;
                }
            }
        }
        if let Some(steps) = explanation.get("steps") {
            let steps = bounded_array(Some(steps), 8)?;
            bounded |= !steps.is_empty();
            for step in steps {
                text(step, "member")?;
                text(step, "ty")?;
                outcome(step)?;
            }
        }
        if let Some(contexts) = explanation.get("contexts") {
            let contexts = bounded_array(Some(contexts), 2)?;
            bounded |= !contexts.is_empty();
            for context in contexts {
                if !matches!(
                    context.get("kind")?.as_str()?,
                    "left_operand" | "right_operand"
                ) {
                    return None;
                }
                text(context, "path")?;
                range(context.get("span")?)?;
            }
        }
        (!bounded || explanation.to_json().len() <= 2048).then_some(())
    }
    validate(explanation).ok_or_else(|| "invalid dispatch explanation".into())
}
