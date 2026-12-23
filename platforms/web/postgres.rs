use crate::{
    abi::roc_host,
    roc_platform_abi::{
        PgRunErr, PgRunErrPayload, PgRunErrTag, PgRunOk, PgRunOkRows as Value,
        PgRunOkRowsPayload as Payload, PgRunOkRowsTag as Tag, PgRunResult, PgRunResultPayload,
        PgRunResultTag, RocHost, RocList, RocListWith, RocStr, SingleOrTransaction,
        SingleOrTransactionSingle, SingleOrTransactionTag,
    },
};
use bytes::BytesMut;
use futures::{pin_mut, TryStreamExt};
use std::collections::VecDeque;
use std::future::{poll_fn, Future};
use std::mem::ManuallyDrop;
use std::pin::Pin;
use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc, Mutex, MutexGuard, OnceLock, PoisonError,
};
use std::task::{Context, Poll};
use std::thread::Thread;
use std::time::Duration;
use tokio::{
    runtime::Runtime,
    sync::Semaphore,
    task::yield_now,
    time::{timeout_at, Instant},
};
use tokio_postgres::{
    config::SslMode,
    types::{Format, FromSql, IsNull, ToSql, Type},
    Client, Config, NoTls, SimpleQueryStream,
};

#[derive(Clone, Debug, PartialEq)]
enum Error {
    InvalidInput,
    Unavailable,
    PoolSaturated,
    TimedOut,
    Database(String),
    CommitUnknown,
    OutputLimit,
    UnexpectedOutput,
    Committed(PgRunErrCommitted),
}

use crate::roc_platform_abi::PgRunErrCommitted;

struct Statement<'a> {
    sql: &'a str,
    // The calling thread owns the entire Roc plan until the call returns.
    params: &'a [RocStr],
}

enum Plan<'a> {
    Single(Statement<'a>),
    Transaction(Vec<Statement<'a>>),
}

impl<'a> Plan<'a> {
    fn statements(&self) -> &[Statement<'a>] {
        match self {
            Self::Single(s) => std::slice::from_ref(s),
            Self::Transaction(batch) => batch,
        }
    }
}

const MAX_ROWS: usize = 1000;
/// The most SQL and parameter bytes one transaction may send: 192 KiB.
const MAX_INPUT: usize = 192 * 1024;
/// The most bytes of rows one transaction may answer: 1 MiB.
const MAX_OUTPUT: usize = 1024 * 1024;
/// The most bytes in one parameter.
const MAX_PARAM: usize = 64 * 1024;
/// The most statements in one transaction, and parameters in one statement.
const MAX_STATEMENTS: usize = 128;
const MAX_PARAMS: usize = 64;
/// The longest deadline a caller may ask for, in milliseconds.
const MAX_DEADLINE_MS: u64 = 60_000;
/// Open connections unless `ROOK_PG_CONNECTIONS` says otherwise, the most it
/// may ask for, and calls that may wait for a connection beyond those.
const CONNECTIONS: usize = 16;
const MAX_CONNECTIONS: usize = 256;
const WAITERS: usize = 32;
/// How long a call may wait for a connection, and a session for its reset.
const SLOT_WAIT: Duration = Duration::from_millis(100);
/// How long other threads may go first for a connection: long enough for a
/// handler to make a run of queries, and short against `SLOT_WAIT`.
const PATIENCE: Duration = Duration::from_millis(5);
const RESET_WAIT: Duration = Duration::from_millis(100);

#[derive(Debug)]
struct TextParam<'a>(&'a str);
impl ToSql for TextParam<'_> {
    fn to_sql(
        &self,
        _: &Type,
        out: &mut BytesMut,
    ) -> Result<IsNull, Box<dyn std::error::Error + Sync + Send>> {
        out.extend_from_slice(self.0.as_bytes());
        Ok(IsNull::No)
    }
    fn accepts(_: &Type) -> bool {
        true
    }
    fn encode_format(&self, _: &Type) -> Format {
        Format::Text
    }
    tokio_postgres::types::to_sql_checked!();
}

struct Raw<'a>(&'a [u8]);
impl<'a> FromSql<'a> for Raw<'a> {
    fn from_sql(_: &Type, raw: &'a [u8]) -> Result<Self, Box<dyn std::error::Error + Sync + Send>> {
        Ok(Self(raw))
    }
    fn accepts(_: &Type) -> bool {
        true
    }
}

#[derive(Debug, PartialEq)]
enum Cell {
    Null,
    Text(String),
    Integer(i64),
    Boolean(bool),
    Real(f64),
    Bytes(Vec<u8>),
}

fn cell(
    row: &tokio_postgres::Row,
    i: usize,
    ty: &Type,
    remaining: &mut usize,
) -> Result<Cell, Error> {
    let Some(Raw(raw)) = row
        .try_get::<_, Option<Raw>>(i)
        .map_err(|_| Error::UnexpectedOutput)?
    else {
        return Ok(Cell::Null);
    };
    charge(remaining, raw.len())?;
    let malformed = |_| Error::UnexpectedOutput;
    Ok(match *ty {
        Type::VOID => Cell::Null,
        Type::BOOL if raw == [0] || raw == [1] => Cell::Boolean(raw[0] == 1),
        Type::INT2 => Cell::Integer(i16::from_be_bytes(raw.try_into().map_err(malformed)?) as i64),
        Type::INT4 => Cell::Integer(i32::from_be_bytes(raw.try_into().map_err(malformed)?) as i64),
        Type::INT8 => Cell::Integer(i64::from_be_bytes(raw.try_into().map_err(malformed)?)),
        Type::FLOAT4 => Cell::Real(f32::from_be_bytes(raw.try_into().map_err(malformed)?) as f64),
        Type::FLOAT8 => Cell::Real(f64::from_be_bytes(raw.try_into().map_err(malformed)?)),
        Type::BYTEA => Cell::Bytes(raw.to_vec()),
        Type::TEXT
        | Type::VARCHAR
        | Type::BPCHAR
        | Type::NAME
        | Type::UNKNOWN
        | Type::JSON
        | Type::JSONB => {
            let bytes = if *ty == Type::JSONB {
                raw.strip_prefix(&[1]).ok_or(Error::UnexpectedOutput)?
            } else {
                raw
            };
            Cell::Text(
                std::str::from_utf8(bytes)
                    .map_err(|_| Error::UnexpectedOutput)?
                    .to_owned(),
            )
        }
        _ => return Err(Error::UnexpectedOutput),
    })
}

#[derive(Default, Debug, PartialEq)]
struct Rows {
    columns: Vec<String>,
    values: Vec<Vec<Cell>>,
}

fn charge(remaining: &mut usize, bytes: usize) -> Result<(), Error> {
    *remaining = remaining.checked_sub(bytes).ok_or(Error::OutputLimit)?;
    Ok(())
}

impl Rows {
    fn push(&mut self, row: &tokio_postgres::Row, remaining: &mut usize) -> Result<(), Error> {
        if self.values.len() >= MAX_ROWS {
            return Err(Error::OutputLimit);
        }
        // Account for the native list and cell slots even for NULL and empty values.
        charge(
            remaining,
            std::mem::size_of::<RocList<Value>>() + row.len() * std::mem::size_of::<Value>(),
        )?;
        if self.values.is_empty() {
            let mut names = std::collections::HashSet::new();
            for c in row.columns() {
                if !names.insert(c.name()) {
                    return Err(Error::UnexpectedOutput);
                }
                charge(remaining, c.name().len() + std::mem::size_of::<RocStr>())?;
                self.columns.push(c.name().to_owned());
            }
        }
        let values = row
            .columns()
            .iter()
            .enumerate()
            .map(|(i, c)| cell(row, i, c.type_(), remaining))
            .collect::<Result<_, _>>()?;
        self.values.push(values);
        Ok(())
    }
}

fn validate(plan: &[Statement<'_>], ms: u64) -> Result<(), Error> {
    if ms == 0 || ms > MAX_DEADLINE_MS || plan.is_empty() || plan.len() > MAX_STATEMENTS {
        return Err(Error::InvalidInput);
    }
    let mut bytes = 0usize;
    for s in plan {
        let sql = s.sql.trim();
        // Require an ordinary SQL keyword first. Reject leading comments and psql meta-commands.
        if sql.is_empty()
            || !sql.as_bytes()[0].is_ascii_alphabetic()
            || sql.contains('\0')
            || s.params.len() > MAX_PARAMS
        {
            return Err(Error::InvalidInput);
        }
        let verb = sql
            .split(|c: char| !c.is_ascii_alphabetic() && c != '_')
            .next()
            .unwrap_or("");
        if [
            "BEGIN",
            "START",
            "COMMIT",
            "END",
            "ROLLBACK",
            "ABORT",
            "PREPARE",
            "SAVEPOINT",
            "RELEASE",
            "DISCARD",
            "SET",
            "RESET",
            "COPY",
            "CALL",
        ]
        .iter()
        .any(|keyword| verb.eq_ignore_ascii_case(keyword))
        {
            return Err(Error::InvalidInput);
        }
        bytes = bytes.checked_add(s.sql.len()).ok_or(Error::InvalidInput)?;
        for param in s.params {
            let p = param.as_str();
            if p.len() > MAX_PARAM || p.contains('\0') {
                return Err(Error::InvalidInput);
            }
            bytes = bytes.checked_add(p.len()).ok_or(Error::InvalidInput)?;
        }
        if bytes > MAX_INPUT {
            return Err(Error::InvalidInput);
        }
    }
    Ok(())
}

type Io = Pin<Box<dyn Future<Output = ()> + Send>>;

/// A session whose socket is read and written by the thread that borrows it.
/// Each has its own single-threaded runtime, so a query wakes no other thread.
/// Nothing reads the socket while the session is idle.
struct Connection {
    /// The statement timeout the session started with.
    timeout_ms: u64,
    client: Client,
    /// The protocol driver, until the server ends the session.
    io: Option<Io>,
    /// The reply to the reset sent after the last borrower's work.
    reset: Option<SimpleQueryStream>,
    reactor: Reactor,
}

struct Reactor(Option<Runtime>);

impl Reactor {
    fn new() -> Result<Self, Error> {
        tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .map(|runtime| Self(Some(runtime)))
            .map_err(|_| Error::Unavailable)
    }

    fn block_on<T>(&self, work: impl Future<Output = T>) -> T {
        self.0
            .as_ref()
            .expect("a reactor runs until it drops")
            .block_on(work)
    }
}

impl Drop for Reactor {
    fn drop(&mut self) {
        // A plain drop would wait for a DNS lookup that outlived its deadline.
        if let Some(runtime) = self.0.take() {
            runtime.shutdown_background();
        }
    }
}

/// Run `work` while driving the socket it depends on.
async fn drive<T>(io: &mut Option<Io>, work: impl Future<Output = T>) -> T {
    fn step(io: &mut Option<Io>, cx: &mut Context<'_>) {
        if io
            .as_mut()
            .is_some_and(|io| io.as_mut().poll(cx).is_ready())
        {
            *io = None;
        }
    }
    pin_mut!(work);
    poll_fn(|cx| {
        step(io, cx);
        if let Poll::Ready(result) = work.as_mut().poll(cx) {
            return Poll::Ready(result);
        }
        step(io, cx);
        Poll::Pending
    })
    .await
}

impl Connection {
    /// Confirm that the last borrower's session state is gone and that the
    /// server has not ended the session since. Only then may it be reused.
    fn ready(&mut self, deadline: Instant) -> bool {
        let Self {
            client,
            io,
            reset,
            reactor,
            ..
        } = self;
        let Some(reply) = reset.take() else {
            return false;
        };
        let confirmed = async {
            pin_mut!(reply);
            while reply.try_next().await?.is_some() {}
            // Let the socket report a close that followed the reply.
            yield_now().await;
            Ok::<_, tokio_postgres::Error>(())
        };
        let confirmed = reactor.block_on(async {
            let limit = deadline.min(Instant::now() + RESET_WAIT);
            timeout_at(limit, drive(io, confirmed)).await
        });
        matches!(confirmed, Ok(Ok(()))) && io.is_some() && !client.is_closed()
    }

    /// Run a plan, then send `reset` without waiting for its reply: `ready`
    /// reads that before the next plan. An error leaves the session unusable.
    fn run(
        &mut self,
        plan: &Plan<'_>,
        ms: u64,
        deadline: Instant,
        reset: &str,
    ) -> Result<Rows, Error> {
        let Self {
            timeout_ms,
            client,
            io,
            reset: resetting,
            reactor,
        } = self;
        let committing = AtomicBool::new(false);
        let work = async {
            let query = timeout_at(
                deadline,
                execute(client, *timeout_ms, plan, ms, &committing),
            );
            pin_mut!(query);
            // tokio-postgres 0.7.18 queues Parse through Sync on the first poll
            // of query_typed_raw. Only a single statement at the startup timeout
            // has no preceding SET or BEGIN. Poll it first, then queue the reset
            // behind Sync, so both leave in one write.
            let pipeline = matches!(plan, Plan::Single(_)) && ms == *timeout_ms;
            let result = match futures::poll!(&mut query) {
                Poll::Ready(result) => result,
                Poll::Pending => {
                    if pipeline && committing.load(Ordering::Relaxed) {
                        *resetting = client.simple_query_raw(reset).await.ok();
                    }
                    query.await
                }
            };
            let rows = match result {
                Ok(result) => result?,
                Err(_) if committing.load(Ordering::Relaxed) => return Err(Error::CommitUnknown),
                Err(_) => return Err(Error::TimedOut),
            };
            // The result is confirmed. A reset that fails from here on only
            // retires the session.
            if resetting.is_none() {
                *resetting = client.simple_query_raw(reset).await.ok();
                // Let the driver write it.
                yield_now().await;
            }
            Ok(rows)
        };
        reactor.block_on(drive(io, work))
    }
}

/// The right to use one of the pool's connections.
///
/// A connection that comes free goes to whichever thread asks first, which is
/// usually the one that just returned it and is on its next query. Handing it
/// to a waiter every time would cost a switch between threads per query. So
/// that no waiter is passed over for long, one that has waited `PATIENCE` is
/// handed the next connection.
struct Slots(Mutex<Queue>);

struct Queue {
    free: usize,
    closed: bool,
    /// Oldest first.
    waiting: VecDeque<Arc<Waiter>>,
}

struct Waiter {
    thread: Thread,
    since: Instant,
    granted: AtomicBool,
}

struct Slot<'a>(&'a Slots);

impl Slots {
    fn new(free: usize) -> Self {
        Self(Mutex::new(Queue {
            free,
            closed: false,
            waiting: VecDeque::new(),
        }))
    }

    fn queue(&self) -> MutexGuard<'_, Queue> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn acquire(&self, until: Instant) -> Result<Slot<'_>, Error> {
        let mut queue = self.queue();
        if queue.closed {
            return Err(Error::Unavailable);
        }
        if queue.free > 0 {
            queue.free -= 1;
            return Ok(Slot(self));
        }
        let waiter = Arc::new(Waiter {
            thread: std::thread::current(),
            since: Instant::now(),
            granted: AtomicBool::new(false),
        });
        queue.waiting.push_back(waiter.clone());
        loop {
            drop(queue);
            std::thread::park_timeout(until.saturating_duration_since(Instant::now()));
            queue = self.queue();
            // Set with the queue locked, by the thread that took it out.
            if waiter.granted.load(Ordering::Relaxed) {
                return Ok(Slot(self));
            }
            let result = if queue.closed {
                Err(Error::Unavailable)
            } else if queue.free > 0 {
                queue.free -= 1;
                Ok(Slot(self))
            } else if Instant::now() >= until {
                Err(Error::PoolSaturated)
            } else {
                continue;
            };
            queue.waiting.retain(|other| !Arc::ptr_eq(other, &waiter));
            // Two slots may have come free for this one wake-up.
            queue.wake_next();
            return result;
        }
    }

    fn close(&self) {
        let mut queue = self.queue();
        queue.closed = true;
        for waiter in &queue.waiting {
            waiter.thread.unpark();
        }
    }

    fn is_closed(&self) -> bool {
        self.queue().closed
    }
}

impl Queue {
    fn wake_next(&self) {
        if self.free > 0 {
            if let Some(next) = self.waiting.front() {
                next.thread.unpark();
            }
        }
    }
}

impl Drop for Slot<'_> {
    fn drop(&mut self) {
        let mut queue = self.0.queue();
        if let Some(next) = queue
            .waiting
            .pop_front_if(|next| next.since.elapsed() >= PATIENCE)
        {
            next.granted.store(true, Ordering::Relaxed);
            next.thread.unpark();
        } else {
            queue.free += 1;
            queue.wake_next();
        }
    }
}

/// The pool size a deployment asked for: 1 to `MAX_CONNECTIONS`.
fn pool_size(setting: Option<&str>) -> Result<usize, Error> {
    let Some(setting) = setting else {
        return Ok(CONNECTIONS);
    };
    setting
        .parse()
        .ok()
        .filter(|size| (1..=MAX_CONNECTIONS).contains(size))
        .ok_or(Error::InvalidInput)
}

struct Pool {
    config: Config,
    tls: Option<tokio_postgres_rustls::MakeRustlsConnect>,
    idle: Mutex<Vec<Connection>>,
    slots: Slots,
    admission: Semaphore,
}

impl Pool {
    fn from_env() -> Result<Self, Error> {
        use rustls::{
            pki_types::{pem::PemObject, CertificateDer},
            ClientConfig, RootCertStore,
        };
        let env = |k| std::env::var(k).map_err(|_| Error::Unavailable);
        if std::env::var_os("PGSERVICE").is_some() || std::env::var_os("PGHOSTADDR").is_some() {
            return Err(Error::Unavailable);
        }
        let host = env("PGHOST")?;
        let tls = match env("PGSSLMODE")?.as_str() {
            "disable" if host == "127.0.0.1" || host == "::1" => None,
            "verify-full" => {
                let mut roots = RootCertStore::empty();
                for cert in CertificateDer::pem_file_iter(env("PGSSLROOTCERT")?)
                    .map_err(|_| Error::Unavailable)?
                {
                    roots
                        .add(cert.map_err(|_| Error::Unavailable)?)
                        .map_err(|_| Error::Unavailable)?;
                }
                if roots.is_empty() {
                    return Err(Error::Unavailable);
                }
                let client = ClientConfig::builder_with_provider(std::sync::Arc::new(
                    rustls::crypto::ring::default_provider(),
                ))
                .with_safe_default_protocol_versions()
                .map_err(|_| Error::Unavailable)?
                .with_root_certificates(roots)
                .with_no_client_auth();
                Some(tokio_postgres_rustls::MakeRustlsConnect::new(client))
            }
            _ => return Err(Error::Unavailable),
        };
        let mut config = Config::new();
        config
            .host(&host)
            .port(
                env("PGPORT")?
                    .parse::<u16>()
                    .map_err(|_| Error::InvalidInput)?,
            )
            .user(&env("PGUSER")?)
            .dbname(&env("PGDATABASE")?)
            .password(env("PGPASSWORD")?)
            .ssl_mode(if tls.is_some() {
                SslMode::Require
            } else {
                SslMode::Disable
            })
            .connect_timeout(Duration::from_secs(3));
        if let Ok(v) = std::env::var("PGOPTIONS") {
            config.options(&v);
        }
        if let Ok(v) = std::env::var("PGAPPNAME") {
            config.application_name(&v);
        }
        let connections = match std::env::var("ROOK_PG_CONNECTIONS") {
            Ok(setting) => pool_size(Some(&setting))?,
            Err(std::env::VarError::NotPresent) => pool_size(None)?,
            Err(std::env::VarError::NotUnicode(_)) => return Err(Error::InvalidInput),
        };
        Ok(Self {
            config,
            tls,
            idle: Mutex::new(Vec::with_capacity(connections)),
            slots: Slots::new(connections),
            admission: Semaphore::new(connections + WAITERS),
        })
    }

    fn close(&self) {
        self.admission.close();
        self.slots.close();
        if let Ok(mut idle) = self.idle.lock() {
            idle.clear();
        }
    }

    fn connect(&self, ms: u64, deadline: Instant) -> Result<Connection, Error> {
        let mut config = self.config.clone();
        let opts = format!(
            "{} -c statement_timeout={}ms",
            config.get_options().unwrap_or_default(),
            ms
        );
        config.options(&opts);
        let reactor = Reactor::new()?;
        let connecting = async {
            Ok::<(Client, Io), tokio_postgres::Error>(if let Some(tls) = &self.tls {
                let (client, io) = config.connect(tls.clone()).await?;
                (
                    client,
                    Box::pin(async move {
                        let _ = io.await;
                    }),
                )
            } else {
                let (client, io) = config.connect(NoTls).await?;
                (
                    client,
                    Box::pin(async move {
                        let _ = io.await;
                    }),
                )
            })
        };
        let (client, io) = reactor
            .block_on(async { timeout_at(deadline, connecting).await })
            .map_err(|_| Error::TimedOut)?
            .map_err(db_error)?;
        Ok(Connection {
            timeout_ms: ms,
            client,
            io: Some(io),
            reset: None,
            reactor,
        })
    }

    fn take(&self, ms: u64, deadline: Instant) -> Result<Connection, Error> {
        loop {
            let candidate = self.idle.lock().map_err(|_| Error::Unavailable)?.pop();
            match candidate {
                Some(mut connection) => {
                    if connection.ready(deadline) {
                        return Ok(connection);
                    }
                }
                None => return self.connect(ms, deadline),
            }
        }
    }

    fn run(&self, plan: Plan<'_>, ms: u64) -> Result<Rows, Error> {
        validate(plan.statements(), ms)?;
        let _admission = self
            .admission
            .try_acquire()
            .map_err(|_| Error::PoolSaturated)?;
        let deadline = Instant::now() + Duration::from_millis(ms);
        let _slot = self
            .slots
            .acquire(deadline.min(Instant::now() + SLOT_WAIT))?;
        let mut connection = self.take(ms, deadline)?;
        let rows = connection.run(&plan, ms, deadline, "DISCARD ALL")?;
        if let Ok(mut idle) = self.idle.lock() {
            if !self.slots.is_closed() {
                idle.push(connection);
            }
        }
        Ok(rows)
    }
}

// A server ERROR rejects the operation. Transport loss after dispatch of a
// single statement (or COMMIT) is ambiguous, including while receiving rows.
fn failure(e: tokio_postgres::Error, may_commit: bool) -> Error {
    match e.code().map(|state| state.code()) {
        Some("40003" | "08007") => Error::CommitUnknown,
        Some(code)
            if e.as_db_error().and_then(|d| d.parsed_severity())
                == Some(tokio_postgres::error::Severity::Error) =>
        {
            Error::Database(code.to_string())
        }
        _ if may_commit => Error::CommitUnknown,
        _ => Error::Unavailable,
    }
}

fn db_error(e: tokio_postgres::Error) -> Error {
    failure(e, false)
}

async fn execute(
    client: &Client,
    startup_ms: u64,
    plan: &Plan<'_>,
    ms: u64,
    committing: &AtomicBool,
) -> Result<Rows, Error> {
    let single = matches!(plan, Plan::Single(_));
    if !single {
        client
            .batch_execute(&format!("BEGIN; SET LOCAL statement_timeout = '{}ms'", ms))
            .await
            .map_err(db_error)?;
    } else if ms != startup_ms {
        // DISCARD ALL restores the startup value before this session is pooled.
        client
            .batch_execute(&format!("SET statement_timeout = '{}ms'", ms))
            .await
            .map_err(db_error)?;
    }
    let mut remaining = MAX_OUTPUT;
    let mut output = Rows::default();
    // Protocol type OID zero asks PostgreSQL to infer types from the SQL.
    // TextParam binds in text format regardless of the inferred type.
    static INFER: OnceLock<Type> = OnceLock::new();
    let infer = INFER.get_or_init(|| {
        Type::new(
            "unspecified".into(),
            0,
            tokio_postgres::types::Kind::Simple,
            String::new(),
        )
    });
    for s in plan.statements() {
        output = Rows::default();

        if single {
            committing.store(true, Ordering::Relaxed);
        }
        let fail = |e| failure(e, single);
        let rows = client
            .query_typed_raw(
                s.sql,
                s.params
                    .iter()
                    .map(|p| (TextParam(p.as_str()), infer.clone())),
            )
            .await
            .map_err(fail)?;
        pin_mut!(rows);
        // Completion, including deferred constraints, is known only after
        // ReadyForQuery. Return the final statement's rows, budgeting all of them.
        while let Some(row) = rows.try_next().await.map_err(fail)? {
            if let Err(e) = output.push(&row, &mut remaining) {
                if !single {
                    return Err(e);
                }
                // Look for completion once. Never consume unbounded output to
                // establish a commit, and never imply rollback after dispatch.
                if rows.try_next().await.map_err(fail)?.is_some() {
                    return Err(Error::CommitUnknown);
                }
                return Err(Error::Committed(match e {
                    Error::OutputLimit => PgRunErrCommitted::OutputLimit,
                    _ => PgRunErrCommitted::UnexpectedOutput,
                }));
            }
        }
    }
    if !single {
        committing.store(true, Ordering::Relaxed);
        client
            .batch_execute("COMMIT")
            .await
            .map_err(|e| failure(e, true))?;
    }
    Ok(output)
}

static POOL: OnceLock<Result<Pool, Error>> = OnceLock::new();

/// Close the initialized pool; do nothing if no transaction initialized it.
pub(crate) fn shutdown() {
    if let Some(Ok(pool)) = POOL.get() {
        pool.close();
    }
}

fn input(plan: &SingleOrTransaction) -> Result<Plan<'_>, Error> {
    fn statement(s: &SingleOrTransactionSingle) -> Statement<'_> {
        Statement {
            sql: s.sql.as_str(),
            params: s.params.as_slice(),
        }
    }
    // SAFETY: the generated discriminant selects the active payload. Borrow only
    // until the call returns, then release the plan on the calling Roc thread.
    match plan.tag {
        SingleOrTransactionTag::Single => Ok(Plan::Single(statement(unsafe {
            plan.borrow_payload_single_unchecked()
        }))),
        SingleOrTransactionTag::Transaction => {
            let list = unsafe { plan.borrow_payload_transaction_unchecked() }.as_slice();
            if list.len() > MAX_STATEMENTS {
                return Err(Error::InvalidInput);
            }
            Ok(Plan::Transaction(list.iter().map(statement).collect()))
        }
    }
}

fn run(plan: &SingleOrTransaction, ms: u64) -> Result<Rows, Error> {
    let pool = POOL
        .get_or_init(Pool::from_env)
        .as_ref()
        .map_err(Clone::clone)?;
    pool.run(input(plan)?, ms)
}

fn to_value(cell: Cell, host: &RocHost) -> Value {
    let (tag, payload) = match cell {
        Cell::Null => (Tag::Null, Payload { null: [] }),
        Cell::Integer(v) => (
            Tag::Integer,
            Payload {
                integer: ManuallyDrop::new(v),
            },
        ),
        Cell::Boolean(v) => (
            Tag::Boolean,
            Payload {
                boolean: ManuallyDrop::new(v),
            },
        ),
        Cell::Real(v) => (
            Tag::Real,
            Payload {
                real: ManuallyDrop::new(v),
            },
        ),
        Cell::Text(v) => (
            Tag::Text,
            Payload {
                text: ManuallyDrop::new(RocStr::from_str(&v, host)),
            },
        ),
        // SAFETY: copies plain bytes into a Roc-owned allocation.
        Cell::Bytes(v) => (
            Tag::Bytes,
            Payload {
                bytes: ManuallyDrop::new(unsafe { RocListWith::<u8, false>::from_slice(&v, host) }),
            },
        ),
    };
    Value { tag, payload }
}

fn to_rows(output: Rows, host: &RocHost) -> PgRunOk {
    // SAFETY: each element transfers exactly one reference into its list.
    // The temporary Rust vectors own no other references to the Roc data.
    let columns: Vec<_> = output
        .columns
        .iter()
        .map(|c| RocStr::from_str(c, host))
        .collect();
    let rows: Vec<_> = output
        .values
        .into_iter()
        .map(|row| {
            let cells: Vec<_> = row.into_iter().map(|v| to_value(v, host)).collect();
            unsafe { RocList::from_slice(&cells, host) }
        })
        .collect();
    unsafe {
        PgRunOk {
            columns: RocList::from_slice(&columns, host),
            rows: RocList::from_slice(&rows, host),
        }
    }
}

fn to_error(error: Error, host: &RocHost) -> PgRunErr {
    use PgRunErrTag as E;
    let tag = match error {
        Error::InvalidInput => E::InvalidInput,
        Error::TimedOut => E::TimedOut,
        Error::Unavailable => E::Unavailable,
        Error::PoolSaturated => E::PoolSaturated,
        Error::CommitUnknown => E::CommitUnknown,
        Error::UnexpectedOutput => E::UnexpectedOutput,
        Error::OutputLimit => E::OutputLimit,
        Error::Committed(reason) => {
            return PgRunErr {
                tag: E::Committed,
                payload: PgRunErrPayload {
                    committed: ManuallyDrop::new(reason),
                },
            }
        }
        Error::Database(code) => {
            return PgRunErr {
                tag: E::Database,
                payload: PgRunErrPayload {
                    database: ManuallyDrop::new(RocStr::from_str(&code, host)),
                },
            }
        }
    };
    PgRunErr {
        tag,
        payload: PgRunErrPayload { invalid_input: [] },
    }
}

#[no_mangle]
pub extern "C" fn hosted_pg_run(plan: SingleOrTransaction, timeout_ms: u64) -> PgRunResult {
    let host = roc_host();
    let result = crate::inline::blocking(|| run(&plan, timeout_ms));
    // SAFETY: hosted effects consume the input once. The result owns its
    // data, independent of any borrowed strings in the completed request.
    unsafe { plan.decref(host) };
    match result {
        Ok(rows) => PgRunResult {
            tag: PgRunResultTag::Ok,
            payload: PgRunResultPayload {
                ok: ManuallyDrop::new(to_rows(rows, host)),
            },
        },
        Err(e) => PgRunResult {
            tag: PgRunResultTag::Err,
            payload: PgRunResultPayload {
                err: ManuallyDrop::new(to_error(e, host)),
            },
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn stmt(sql: &str) -> Statement<'_> {
        Statement { sql, params: &[] }
    }
    fn query(sql: &str) -> Plan<'_> {
        Plan::Single(stmt(sql))
    }
    fn batch<'a>(sql: &[&'a str]) -> Plan<'a> {
        Plan::Transaction(sql.iter().map(|s| stmt(s)).collect())
    }

    #[test]
    fn validates_limits_and_rejects_control() {
        assert_eq!(validate(&[stmt("SELECT 1")], 6000), Ok(()));
        for s in [
            "COMMIT",
            "BEGIN/**/",
            "rOlLbAcK",
            "/* comment */ COMMIT",
            " SET ROLE x",
            ";ROLLBACK",
            "CALL p()",
        ] {
            assert_eq!(validate(&[stmt(s)], 6000), Err(Error::InvalidInput));
        }
        assert_eq!(validate(&[stmt("SELECT 1")], 0), Err(Error::InvalidInput));
        assert_eq!(validate(&[], 6000), Err(Error::InvalidInput));
    }
    #[test]
    fn validates_borrowed_params() {
        let host = crate::roc_platform_abi::make_roc_host(std::ptr::null_mut());
        let check = |params: &[RocStr]| {
            validate(
                &[Statement {
                    sql: "SELECT $1",
                    params,
                }],
                5000,
            )
        };
        let value = RocStr::from_str("O'Brien", &host);
        assert_eq!(check(&[value; MAX_PARAMS]), Ok(()));
        assert_eq!(check(&[value; MAX_PARAMS + 1]), Err(Error::InvalidInput));
        assert_eq!(
            check(&[RocStr::from_str("x\0y", &host)]),
            Err(Error::InvalidInput)
        );
        let long = RocStr::from_str(&"a".repeat(MAX_PARAM + 1), &host);
        assert_eq!(check(&[long]), Err(Error::InvalidInput));
        // SAFETY: validation only borrowed the single owned allocation.
        unsafe { long.decref(&host) };
    }

    #[test]
    #[ignore]
    fn live_pool_reset_before_reuse() {
        let pool = Pool::from_env().unwrap();
        let id = |rows: Rows| match rows.values[0][0] {
            Cell::Integer(n) => n,
            _ => panic!("expected a backend PID"),
        };
        let pid = id(pool.run(query("SELECT pg_backend_pid()"), 5000).unwrap());
        let check = "SELECT pg_backend_pid(),
            coalesce(current_setting('rook.marker', true), '') = '' AS clean_setting,
            NOT EXISTS (SELECT FROM pg_locks WHERE locktype='advisory'
                        AND pid=pg_backend_pid()) AS no_locks,
            to_regclass('pg_temp.rook_probe') IS NULL AS no_temp,
            NOT EXISTS (SELECT FROM pg_listening_channels()) AS no_listeners";
        let mark = "SELECT pg_backend_pid(), set_config('rook.marker', 'borrower', false),
                    pg_advisory_lock(82716)";
        for (plan, ms) in [
            (query(mark), 5000),
            (
                batch(&[
                    "CREATE TEMP TABLE rook_probe(i int)",
                    "LISTEN rook_probe",
                    "SELECT pg_backend_pid()",
                ]),
                5000,
            ),
            (query(mark), 250),
        ] {
            let rows = pool.run(plan, ms).unwrap();
            assert_eq!(id(rows), pid);
            let rows = pool.run(query(check), 5000).unwrap();
            assert_eq!(
                rows.values,
                vec![vec![
                    Cell::Integer(pid),
                    Cell::Boolean(true),
                    Cell::Boolean(true),
                    Cell::Boolean(true),
                    Cell::Boolean(true)
                ]]
            );
        }
        assert!(pool.run(query("SELECT pg_sleep(1)"), 50).is_err());
        assert_ne!(
            id(pool.run(query("SELECT pg_backend_pid()"), 5000).unwrap()),
            pid
        );
    }

    #[test]
    #[ignore]
    fn live_pool_failed_reset_keeps_the_result_and_retires_the_session() {
        let pool = Pool::from_env().unwrap();
        let soon = || Instant::now() + Duration::from_secs(5);
        for (reset, reusable) in [
            ("DISCARD ALL", true),
            ("SELECT 1 / 0", false),
            ("SELECT pg_sleep(1)", false),
        ] {
            for plan in [query("SELECT 42"), batch(&["SELECT 42"])] {
                let mut connection = pool.connect(5000, soon()).unwrap();
                assert!(!connection.ready(soon()));
                let rows = connection.run(&plan, 5000, soon(), reset).unwrap();
                assert_eq!(rows.values, vec![vec![Cell::Integer(42)]]);
                assert_eq!(connection.ready(soon()), reusable, "{reset}");
            }
        }
    }

    #[test]
    #[ignore]
    fn live_pool_replaces_a_session_the_server_ended_while_idle() {
        let pool = Pool::from_env().unwrap();
        let pid = |rows: Rows| match rows.values[0][0] {
            Cell::Integer(n) => n,
            _ => panic!("expected a backend PID"),
        };
        let first = pid(pool.run(query("SELECT pg_backend_pid()"), 5000).unwrap());
        let mut other = pool
            .connect(5000, Instant::now() + Duration::from_secs(5))
            .unwrap();
        let end = format!("SELECT pg_terminate_backend({first}, 2000)");
        let deadline = Instant::now() + Duration::from_secs(5);
        let ended = other.run(&query(&end), 5000, deadline, "DISCARD ALL");
        assert_eq!(ended.unwrap().values, vec![vec![Cell::Boolean(true)]]);
        let second = pid(pool.run(query("SELECT pg_backend_pid()"), 5000).unwrap());
        assert_ne!(first, second);
    }

    #[test]
    fn the_pool_size_is_bounded() {
        assert_eq!(pool_size(None), Ok(CONNECTIONS));
        assert_eq!(pool_size(Some("1")), Ok(1));
        assert_eq!(pool_size(Some("256")), Ok(MAX_CONNECTIONS));
        for bad in ["", "0", "257", "-1", "8.0", "many"] {
            assert_eq!(pool_size(Some(bad)), Err(Error::InvalidInput), "{bad}");
        }
    }

    #[test]
    fn a_wait_for_a_slot_ends_at_its_deadline_or_when_one_is_free() {
        let slots = Slots::new(1);
        let held = slots.acquire(Instant::now()).ok().unwrap();
        let soon = Instant::now() + Duration::from_millis(20);
        assert_eq!(slots.acquire(soon).err(), Some(Error::PoolSaturated));
        assert!(slots.queue().waiting.is_empty());
        let later = Instant::now() + Duration::from_secs(5);
        std::thread::scope(|scope| {
            let waiting = scope.spawn(|| slots.acquire(later).is_ok());
            std::thread::sleep(Duration::from_millis(1));
            drop(held);
            assert!(waiting.join().unwrap());
        });
        assert_eq!(slots.queue().free, 1);
    }

    #[test]
    fn a_waiter_is_handed_a_slot_that_others_keep_retaking() {
        let slots = Slots::new(1);
        let waited = AtomicBool::new(false);
        let later = || Instant::now() + Duration::from_secs(5);
        std::thread::scope(|scope| {
            let held = slots.acquire(later()).ok().unwrap();
            scope.spawn(|| {
                let _slot = slots.acquire(later()).ok().unwrap();
                waited.store(true, Ordering::SeqCst);
            });
            while slots.queue().waiting.is_empty() {
                std::thread::yield_now();
            }
            std::thread::sleep(PATIENCE);
            drop(held);
            // The slot is the waiter's already, so this comes after it.
            let _slot = slots.acquire(later()).ok().unwrap();
            assert!(waited.load(Ordering::SeqCst));
        });
    }

    #[test]
    fn slots_are_never_lost_or_shared_under_contention() {
        let slots = Slots::new(3);
        let held = std::sync::atomic::AtomicUsize::new(0);
        std::thread::scope(|scope| {
            for _ in 0..16 {
                scope.spawn(|| {
                    for _ in 0..2000 {
                        let slot = slots
                            .acquire(Instant::now() + Duration::from_secs(20))
                            .ok()
                            .unwrap();
                        assert!(held.fetch_add(1, Ordering::SeqCst) < 3);
                        std::thread::yield_now();
                        held.fetch_sub(1, Ordering::SeqCst);
                        drop(slot);
                    }
                });
            }
        });
        let queue = slots.queue();
        assert_eq!((queue.free, queue.waiting.len()), (3, 0));
    }

    #[test]
    fn closing_ends_every_wait_for_a_slot() {
        let slots = Slots::new(1);
        let _held = slots.acquire(Instant::now()).ok().unwrap();
        let later = Instant::now() + Duration::from_secs(5);
        std::thread::scope(|scope| {
            let waiting = [(); 2].map(|()| scope.spawn(|| slots.acquire(later).err()));
            while slots.queue().waiting.len() < 2 {
                std::thread::yield_now();
            }
            slots.close();
            for waiter in waiting {
                assert_eq!(waiter.join().unwrap(), Some(Error::Unavailable));
            }
        });
        assert_eq!(
            slots.acquire(Instant::now()).err(),
            Some(Error::Unavailable)
        );
    }

    #[test]
    #[ignore]
    fn live_pool() {
        let p = Pool::from_env().unwrap();
        assert_eq!(
            p.run(
                query("SELECT ssl FROM pg_stat_ssl WHERE pid=pg_backend_pid()"),
                5000
            )
            .unwrap()
            .values,
            vec![vec![Cell::Boolean(true)]]
        );
        let mut mismatch = Pool::from_env().unwrap();
        let mut wrong = Config::new();
        wrong
            .host("wrong-name.invalid")
            .hostaddr("127.0.0.1".parse().unwrap())
            .port(std::env::var("PGPORT").unwrap().parse().unwrap())
            .user(&std::env::var("PGUSER").unwrap())
            .dbname(&std::env::var("PGDATABASE").unwrap())
            .password(std::env::var("PGPASSWORD").unwrap())
            .ssl_mode(SslMode::Require);
        mismatch.config = wrong;
        assert!(mismatch
            .connect(5000, Instant::now() + Duration::from_secs(5))
            .is_err());
        for (sql, state) in [
            ("SELECT 1/0", "22012"),
            ("DO $$ BEGIN RAISE SQLSTATE 'X9001'; END $$", "X9001"),
            ("SELECT 1; SELECT 2", "42601"),
        ] {
            assert_eq!(p.run(query(sql), 5000), Err(Error::Database(state.into())));
        }
        let deferred = batch(&[
            "CREATE TEMP TABLE at_commit (id int UNIQUE DEFERRABLE INITIALLY DEFERRED)",
            "INSERT INTO at_commit VALUES (1),(1)",
        ]);
        assert_eq!(p.run(deferred, 5000), Err(Error::Database("23505".into())));
        let held: Vec<_> = (0..CONNECTIONS)
            .map(|_| p.slots.acquire(Instant::now()).ok().unwrap())
            .collect();
        assert_eq!(p.run(query("SELECT 1"), 200), Err(Error::PoolSaturated));
        drop(held);
        assert!(matches!(
            p.run(batch(&["SELECT pg_sleep(1)"]), 50),
            Err(Error::TimedOut) | Err(Error::Database(_))
        ));
        for ms in [5000, 250, 5000] {
            let rows = p
                .run(
                    query("SELECT current_setting('statement_timeout') AS d"),
                    ms,
                )
                .unwrap();
            assert_eq!(
                rows.values[0][0],
                Cell::Text(if ms == 250 { "250ms" } else { "5s" }.into())
            );
        }
        let host = crate::roc_platform_abi::make_roc_host(std::ptr::null_mut());
        let params = [RocStr::from_str("x|y\n'z", &host)];
        let single = Plan::Single(Statement {
            sql: "SELECT $1::text AS note, NULL::text AS absent, 42 AS n, ''::text AS e",
            params: &params,
        });
        let result = p.run(single, 5000).unwrap();
        assert_eq!(result.columns, ["note", "absent", "n", "e"]);
        assert_eq!(
            result.values,
            vec![vec![
                Cell::Text("x|y\n'z".into()),
                Cell::Null,
                Cell::Integer(42),
                Cell::Text("".into())
            ]]
        );
        let big = "SELECT generate_series(1,1001)";
        assert_eq!(
            p.run(query(big), 5000),
            Err(Error::Committed(PgRunErrCommitted::OutputLimit))
        );
        assert_eq!(p.run(batch(&[big]), 5000), Err(Error::OutputLimit));
        assert_eq!(
            p.run(query("SELECT 42"), 5000).unwrap().values[0][0],
            Cell::Integer(42)
        );
        p.close();
        assert!(p.idle.lock().unwrap().is_empty());
        assert!(p.run(query("SELECT 1"), 500).is_err());
    }
}
