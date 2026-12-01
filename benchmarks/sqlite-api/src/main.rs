#[allow(dead_code)]
#[path = "../../case-studies/src/aot.rs"]
mod aot;

use anyhow::{Context, Result, bail, ensure};
use rusqlite::{Connection, OpenFlags, Statement, params};
use serde::Serialize;
use std::borrow::Cow;
use std::env;
use std::io::{self, Write};
use std::net::{SocketAddr, TcpListener};
use std::path::Path;
use tiny_http::{Header, Method, Request, Response, Server, StatusCode};

const LIST: &str =
    "SELECT id, name FROM items WHERE category = ?1 AND id > ?2 ORDER BY id LIMIT ?3";

struct Query<'a> {
    category: Cow<'a, str>,
    after: Cow<'a, str>,
    limit: Cow<'a, str>,
}

fn query_fields(raw: &str) -> Option<Query<'_>> {
    if raw.len() > 1024 {
        return None;
    }
    let (mut category, mut after, mut limit) = (None, None, None);
    for (key, value) in form_urlencoded::parse(raw.as_bytes()) {
        let slot = match key.as_ref() {
            "category" => &mut category,
            "after" => &mut after,
            "limit" => &mut limit,
            _ => return None,
        };
        if slot.is_some() || value.contains('\0') {
            return None;
        }
        *slot = Some(value);
    }
    Some(Query {
        category: category?,
        after: after.unwrap_or(Cow::Borrowed("0")),
        limit: limit.unwrap_or(Cow::Borrowed("25")),
    })
}

fn decimal(value: &str) -> Option<u32> {
    if !value.bytes().all(|byte| byte.is_ascii_digit()) {
        return None;
    }
    value.parse().ok()
}

#[derive(Serialize)]
struct Item {
    id: u32,
    name: String,
}

enum Handler {
    Rust,
    Squid(aot::Guest),
}

impl Handler {
    fn validate(&mut self, query: &Query<'_>) -> Result<Option<(u32, u32)>> {
        match self {
            Self::Rust => Ok((|| {
                if query.category.is_empty()
                    || query.category.len() > 32
                    || !query.category.bytes().all(|byte| {
                        byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'-'
                    })
                {
                    return None;
                }
                let after = decimal(&query.after)?;
                let limit = decimal(&query.limit)?;
                (1..=100).contains(&limit).then_some((after, limit))
            })()),
            Self::Squid(guest) => {
                let result = guest.array(
                    "validate",
                    1,
                    &[
                        query.category.as_bytes(),
                        b"\0",
                        query.after.as_bytes(),
                        b"\0",
                        query.limit.as_bytes(),
                    ],
                )?;
                if result.is_empty() {
                    return Ok(None);
                }
                ensure!(result.len() == 8, "invalid validation response");
                let after = u32::from_le_bytes(result[..4].try_into()?);
                let limit = u32::from_le_bytes(result[4..].try_into()?);
                Ok(Some((after, limit)))
            }
        }
    }

    fn encode(&mut self, items: &[Item]) -> Result<Vec<u8>> {
        match self {
            Self::Rust => Ok(serde_json::to_vec(items)?),
            Self::Squid(guest) => {
                let size = items.iter().map(|item| 8 + item.name.len()).sum();
                guest.with_array_input(
                    "encode_items",
                    1,
                    size,
                    |packet| {
                        let mut cursor = io::Cursor::new(packet);
                        for item in items {
                            cursor.write_all(&item.id.to_le_bytes())?;
                            cursor.write_all(&u32::try_from(item.name.len())?.to_le_bytes())?;
                            cursor.write_all(item.name.as_bytes())?;
                        }
                        Ok(())
                    },
                    |body| Ok(body.to_vec()),
                )
            }
        }
    }
}

fn list_items(
    handler: &mut Handler,
    statement: &mut Statement<'_>,
    raw: &str,
) -> Result<(u16, Vec<u8>)> {
    let bad_query = || (400, br#"{"error":"invalid query"}"#.to_vec());
    let Some(query) = query_fields(raw) else {
        return Ok(bad_query());
    };
    let Some((after, limit)) = handler.validate(&query)? else {
        return Ok(bad_query());
    };
    let items = statement
        .query_map(params![query.category.as_ref(), after, limit], |row| {
            Ok(Item {
                id: row.get(0)?,
                name: row.get(1)?,
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    Ok((200, handler.encode(&items)?))
}

fn respond(
    request: Request,
    handler: &mut Handler,
    statement: &mut Statement<'_>,
) -> io::Result<()> {
    let (route, query) = request.url().split_once('?').unwrap_or((request.url(), ""));
    let (status, body) = if route != "/items" {
        (404, br#"{"error":"not found"}"#.to_vec())
    } else if request.method() != &Method::Get {
        (405, br#"{"error":"method not allowed"}"#.to_vec())
    } else {
        list_items(handler, statement, query).unwrap_or_else(|error| {
            eprintln!("{error:#}");
            (500, br#"{"error":"catalog unavailable"}"#.to_vec())
        })
    };
    let mut response = Response::from_data(body)
        .with_status_code(StatusCode(status))
        .with_header(Header::from_bytes("Content-Type", "application/json").unwrap());
    if status == 405 {
        response.add_header(Header::from_bytes("Allow", "GET").unwrap());
    }
    request.respond(response)
}

fn main() -> Result<()> {
    let args: Vec<_> = env::args_os().skip(1).collect();
    let (db, address, mut handler) = match args.as_slice() {
        [db, address] => (db, address, Handler::Rust),
        [db, address, module] => (
            db,
            address,
            Handler::Squid(aot::Guest::load(Path::new(module))?),
        ),
        _ => bail!("Usage: squid-sqlite-api DATABASE LOOPBACK_ADDRESS [CATALOG.so]"),
    };
    let address: SocketAddr = address.to_str().context("invalid address")?.parse()?;
    ensure!(address.ip().is_loopback(), "use a loopback address");
    let db = Connection::open_with_flags(db, OpenFlags::SQLITE_OPEN_READ_ONLY)?;
    let mut statement = db.prepare(LIST)?;
    let listener = TcpListener::bind(address)?;
    // On Linux the accepted sockets inherit this setting. Both handlers send
    // multi-write responses without waiting for delayed TCP acknowledgements.
    socket2::SockRef::from(&listener).set_tcp_nodelay(true)?;
    let server = Server::from_listener(listener, None).map_err(|error| anyhow::anyhow!(error))?;
    println!("{}", server.server_addr());
    for request in server.incoming_requests() {
        if let Err(error) = respond(request, &mut handler, &mut statement) {
            eprintln!("send response: {error}");
        }
    }
    Ok(())
}
