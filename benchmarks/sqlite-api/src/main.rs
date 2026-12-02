#[allow(dead_code)]
#[path = "../../case-studies/src/aot.rs"]
mod aot;
mod callback;

use anyhow::{Context, Result, bail, ensure};
use callback::CallbackGuest;
use rusqlite::{Connection, OpenFlags, Statement, params};
use serde::Serialize;
use std::borrow::Cow;
use std::env;
use std::io;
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

type Reply = (u16, Vec<u8>);

struct SqliteCatalog<'db> {
    list: Statement<'db>,
    request: Vec<u8>,
    batch: Vec<u8>,
}

fn sqlite_exchange<'a>(catalog: &'a mut SqliteCatalog<'_>, command: &[u8]) -> Result<&'a [u8]> {
    if command.is_empty() {
        return Ok(&catalog.request);
    }
    ensure!(command.len() >= 9, "short list command");
    let after = u32::from_le_bytes(command[..4].try_into()?);
    let limit = u32::from_le_bytes(command[4..8].try_into()?);
    let category = std::str::from_utf8(&command[8..])?;
    catalog.batch.clear();
    catalog.batch.push(0);
    if let Err(error) = append_rows(
        &mut catalog.list,
        &mut catalog.batch,
        category,
        after,
        limit,
    ) {
        eprintln!("SQLite list: {error:#}");
        catalog.batch.clear();
    }
    Ok(&catalog.batch)
}

fn append_rows(
    statement: &mut Statement<'_>,
    batch: &mut Vec<u8>,
    category: &str,
    after: u32,
    limit: u32,
) -> Result<()> {
    let mut rows = statement.query(params![category, after, limit])?;
    while let Some(row) = rows.next()? {
        let id = row.get::<_, u32>(0)?;
        let name = row.get_ref(1)?.as_str()?.as_bytes();
        batch.extend_from_slice(&id.to_le_bytes());
        batch.extend_from_slice(&u32::try_from(name.len())?.to_le_bytes());
        batch.extend_from_slice(name);
    }
    Ok(())
}

enum Handler<'db> {
    Rust(Statement<'db>),
    Squid(CallbackGuest<SqliteCatalog<'db>>),
}

impl Handler<'_> {
    fn list_items(&mut self, raw: &str) -> Result<Reply> {
        let query = query_fields(raw);
        match self {
            Self::Rust(statement) => list_items_rust(statement, query),
            Self::Squid(guest) => {
                {
                    let mut state = guest.state_mut();
                    let request = &mut state.request;
                    request.clear();
                    if let Some(query) = query {
                        request.extend_from_slice(query.category.as_bytes());
                        request.push(0);
                        request.extend_from_slice(query.after.as_bytes());
                        request.push(0);
                        request.extend_from_slice(query.limit.as_bytes());
                    }
                }
                guest.with_result("serve", |reply| {
                    let status = reply.get(..4).context("short HTTP status")?;
                    let status = u16::try_from(u32::from_le_bytes(status.try_into()?))?;
                    Ok((status, reply[4..].to_vec()))
                })
            }
        }
    }
}

fn list_items_rust(statement: &mut Statement<'_>, query: Option<Query<'_>>) -> Result<Reply> {
    let bad_query = || (400, br#"{"error":"invalid query"}"#.to_vec());
    let Some(query) = query else {
        return Ok(bad_query());
    };
    if query.category.is_empty()
        || query.category.len() > 32
        || !query
            .category
            .bytes()
            .all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'-')
    {
        return Ok(bad_query());
    }
    let (Some(after), Some(limit)) = (decimal(&query.after), decimal(&query.limit)) else {
        return Ok(bad_query());
    };
    if !(1..=100).contains(&limit) {
        return Ok(bad_query());
    }
    let items = statement
        .query_map(params![query.category.as_ref(), after, limit], |row| {
            Ok(Item {
                id: row.get(0)?,
                name: row.get(1)?,
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    Ok((200, serde_json::to_vec(&items)?))
}

fn respond(request: Request, handler: &mut Handler<'_>) -> io::Result<()> {
    let (route, query) = request.url().split_once('?').unwrap_or((request.url(), ""));
    let (status, body) = if route != "/items" {
        (404, br#"{"error":"not found"}"#.to_vec())
    } else if request.method() != &Method::Get {
        (405, br#"{"error":"method not allowed"}"#.to_vec())
    } else {
        handler.list_items(query).unwrap_or_else(|error| {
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
    let (db, address, module) = match args.as_slice() {
        [db, address] => (db, address, None),
        [db, address, module] => (db, address, Some(module)),
        _ => bail!("Usage: squid-sqlite-api DATABASE LOOPBACK_ADDRESS [CATALOG.so]"),
    };
    let address: SocketAddr = address.to_str().context("invalid address")?.parse()?;
    ensure!(address.ip().is_loopback(), "use a loopback address");
    let db = Connection::open_with_flags(db, OpenFlags::SQLITE_OPEN_READ_ONLY)?;
    let list = db.prepare(LIST)?;
    let mut handler = match module {
        Some(path) => Handler::Squid(CallbackGuest::load(
            Path::new(path),
            SqliteCatalog {
                list,
                request: Vec::new(),
                batch: Vec::new(),
            },
            sqlite_exchange,
        )?),
        None => Handler::Rust(list),
    };
    let listener = TcpListener::bind(address)?;
    // On Linux the accepted sockets inherit this setting. Both handlers send
    // multi-write responses without waiting for delayed TCP acknowledgements.
    socket2::SockRef::from(&listener).set_tcp_nodelay(true)?;
    let server = Server::from_listener(listener, None).map_err(|error| anyhow::anyhow!(error))?;
    println!("{}", server.server_addr());
    for request in server.incoming_requests() {
        if let Err(error) = respond(request, &mut handler) {
            eprintln!("send response: {error}");
        }
    }
    Ok(())
}
