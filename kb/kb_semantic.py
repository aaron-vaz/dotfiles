"""Local semantic and hybrid search over the knowledge base.

search-kb.sh delegates here; setup-semantic.sh installs the dependencies.

    kb_semantic.py search --kb-root ROOT --private-dir DIR --mode semantic|hybrid [filters] -- QUERY
    kb_semantic.py rebuild --kb-root ROOT --private-dir DIR
    kb_semantic.py status --kb-root ROOT --private-dir DIR
    kb_semantic.py fetch-model

Only fetch-model touches the network. KB text never leaves the machine.
Exit codes: 2 usage, 3 backend or model not installed, 4 unusable index.

Environment: KB_SEMANTIC_CACHE (default ~/.cache/agent-kb), KB_SEMANTIC_EMBEDDER=fake
(deterministic stand-in for tests), KB_SEMANTIC_STATS=1 (embed counts on stderr).
"""

import argparse
import contextlib
import fcntl
import hashlib
import json
import math
import os
import re
import sqlite3
import stat
import sys

# The corpus never comes from here, only the sibling parser: installed copies are
# symlinks into the repo. Bytecode is off for this import alone so the repo gets no
# __pycache__ while installed packages keep theirs.
sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
_write_bytecode = sys.dont_write_bytecode
sys.dont_write_bytecode = True
import kbentry  # noqa: E402

sys.dont_write_bytecode = _write_bytecode

MODEL = "BAAI/bge-small-en-v1.5"
FAKE_MODEL = "fake-hash-384"
DIM = 384
# Bump when the tables, the chunking or the embedding input change.
SCHEMA = 2
PASSAGE_WORDS = 120
# A section with fewer words than this, [[links]] aside, shares a neighbour's passage.
MIN_SECTION_WORDS = 20
PREVIEW_CHARS = 300
RRF_K = 60
DEFAULT_LIMIT = 10
SLOW_BUILD_DOCUMENTS = 20
EXIT_NOT_INSTALLED = 3
EXIT_BAD_INDEX = 4
SETUP_HINT = "run kb/setup-semantic.sh from the dotfiles repo"
# Delimits tags in their column so a tag filter cannot match part of another tag.
TAG_SEP = "\x1f"
# No space just inside the brackets, so a shell [[ test ]] is not taken for a link.
LINK = re.compile(r"\[\[(?!\s)[^\[\]\n]+(?<!\s)\]\]")
LINK_LABEL = re.compile(r"\b(?:related|see also|see)\s*:", re.IGNORECASE)


class Failure(Exception):
    def __init__(self, message, code):
        super().__init__(message)
        self.code = code


def note(message):
    print("kb_semantic: " + message, file=sys.stderr)


def cache_dir():
    configured = os.environ.get("KB_SEMANTIC_CACHE") or os.path.expanduser("~/.cache/agent-kb")
    return os.path.abspath(configured)


def private_directory(path):
    os.makedirs(path, mode=0o700, exist_ok=True)
    # makedirs leaves existing directories, and any new parents, as they were.
    if stat.S_IMODE(os.stat(path).st_mode) != 0o700:
        os.chmod(path, 0o700)


def model_name():
    return FAKE_MODEL if os.environ.get("KB_SEMANTIC_EMBEDDER") == "fake" else MODEL


def load_sqlite_vec():
    try:
        import sqlite_vec
    except ImportError as error:
        raise Failure("sqlite-vec is not available ({}) - {}".format(error, SETUP_HINT), EXIT_NOT_INSTALLED)
    if not hasattr(sqlite3.Connection, "enable_load_extension"):
        raise Failure("this Python cannot load SQLite extensions - " + SETUP_HINT, EXIT_NOT_INSTALLED)
    return sqlite_vec


class FakeEmbedder:
    """Hashed bag of words. hashlib, not hash(), which differs between processes."""

    def _vector(self, text):
        vector = [0.0] * DIM
        for token in re.findall(r"[a-z0-9]+", text.lower()) or [""]:
            digest = hashlib.sha256(token.encode("utf-8")).digest()
            vector[int.from_bytes(digest[:4], "big") % DIM] += 1.0
        norm = math.sqrt(sum(value * value for value in vector))
        return [value / norm for value in vector]

    def documents(self, texts):
        return [self._vector(text) for text in texts]

    def query(self, text):
        return self._vector(text)


class FastEmbedder:
    def __init__(self, download=False):
        os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"
        os.environ["DO_NOT_TRACK"] = "1"
        if not download:
            # huggingface_hub reads this when it is imported, so it is set first.
            os.environ["HF_HUB_OFFLINE"] = "1"
        try:
            from fastembed import TextEmbedding
        except ImportError as error:
            raise Failure("fastembed is not available ({}) - {}".format(error, SETUP_HINT), EXIT_NOT_INSTALLED)
        if not download:
            # Its own log lines would bury the one message that says what to do.
            from loguru import logger
            logger.disable("fastembed")
        # Explicit: the library's default lives under TMPDIR, which gets purged.
        models = os.path.join(cache_dir(), "models")
        private_directory(cache_dir())
        private_directory(models)
        try:
            self.model = TextEmbedding(MODEL, cache_dir=models, local_files_only=not download)
        except Exception as error:
            what = "could not be downloaded" if download else "is not in " + models
            raise Failure("model {} {} ({}) - {}".format(MODEL, what, type(error).__name__, SETUP_HINT),
                          EXIT_NOT_INSTALLED)

    def documents(self, texts):
        return [vector.tolist() for vector in self.model.passage_embed(texts, batch_size=16)]

    def query(self, text):
        return next(iter(self.model.query_embed(text))).tolist()


def make_embedder(download=False):
    return FakeEmbedder() if model_name() == FAKE_MODEL else FastEmbedder(download)


def corpus_key(kb_root, private_dir):
    dirs = [os.path.realpath(os.path.join(kb_root, "entries")), os.path.realpath(private_dir)]
    return hashlib.sha256("\n".join(dirs).encode("utf-8", "surrogateescape")).hexdigest()[:16]


def database_path(key):
    slug = re.sub(r"[^a-z0-9]+", "-", model_name().lower()).strip("-")
    return os.path.join(cache_dir(), "index", "{}-{}-d{}-s{}.db".format(key, slug, DIM, SCHEMA))


@contextlib.contextmanager
def locked(path):
    """Held across refresh AND reads: rebuild unlinks the database file."""
    private_directory(cache_dir())
    private_directory(os.path.dirname(path))
    with open(path + ".lock", "a") as handle:
        os.chmod(handle.name, 0o600)
        fcntl.flock(handle, fcntl.LOCK_EX)
        yield


def connect(path):
    sqlite_vec = load_sqlite_vec()
    db = sqlite3.connect(path, isolation_level=None, timeout=60)
    db.enable_load_extension(True)
    sqlite_vec.load(db)
    db.enable_load_extension(False)
    os.chmod(path, 0o600)
    return db


def expected_meta(key):
    return {"model": model_name(), "dim": str(DIM), "schema": str(SCHEMA), "corpus": key}


def check_meta(db, key):
    stored = dict(db.execute("SELECT key, value FROM meta"))
    if stored != expected_meta(key):
        raise Failure("index does not match this model, schema or corpus - run search-kb.sh --rebuild-semantic",
                      EXIT_BAD_INDEX)


def initialise(db, key):
    if db.execute("SELECT 1 FROM sqlite_master WHERE name = 'meta'").fetchone():
        check_meta(db, key)
        return
    db.execute("CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT)")
    db.execute("CREATE TABLE docs(ekey TEXT PRIMARY KEY, hash TEXT, slug TEXT, name TEXT, description TEXT,"
               " type TEXT, status TEXT, date TEXT, project TEXT, tags TEXT, visibility TEXT,"
               " archived INTEGER, path TEXT)")
    db.execute("CREATE TABLE passages(id INTEGER PRIMARY KEY, ekey TEXT, heading TEXT, line INTEGER,"
               " text TEXT, vec BLOB NOT NULL)")
    db.execute("CREATE INDEX passages_ekey ON passages(ekey)")
    db.execute("CREATE VIRTUAL TABLE passages_fts USING fts5(meta, heading, body, tokenize='porter unicode61')")
    db.executemany("INSERT INTO meta VALUES(?, ?)", expected_meta(key).items())


def split_passages(entry):
    """(heading, line, text) for each passage of an entry.

    A section is cut every PASSAGE_WORDS words, a short tail excepted. One under MIN_SECTION_WORDS joins the
    passage before it, or the next one if there is none with room. A joined section's
    heading goes into the text, so it stays searchable. A section holding nothing but
    [[links]] is left out: it would match on slugs alone and show no content.
    """
    passages = []  # [heading, line, words]
    # Short sections still waiting for a passage, and their word count without links.
    held, held_count = None, 0

    def join(passage, section, words):
        # The first section with text names the passage and gives it its line.
        if passage[1] is None and words:
            passage[0], passage[1] = section.heading, words[0][1]
        elif section.level:
            passage[2].extend(["#" * section.level] + section.heading.split())
        passage[2].extend(word for word, _ in words)

    def count_words(text):
        return sum(1 for word in LINK.sub(" ", text).split() if re.search(r"[^\W_]", word))

    for section in entry.sections:
        unlinked = LINK.sub(" ", section.text)
        if unlinked != section.text and not re.search(r"[^\W_]", LINK_LABEL.sub(" ", unlinked)):
            continue
        count = count_words(section.text)
        first = section.line + 1 if section.level else section.line
        words = [(word, number) for number, line in enumerate(section.text.split("\n"), first)
                 for word in line.split()]
        if count < MIN_SECTION_WORDS:
            if not held and passages and (
                    len(passages[-1][2]) + len(words) <= PASSAGE_WORDS + MIN_SECTION_WORDS):
                join(passages[-1], section, words)
                continue
            held = held or [None, None, []]
            join(held, section, words)
            held_count += count
            if held_count >= MIN_SECTION_WORDS:
                passages.append(held)
                held, held_count = None, 0
            continue
        chunks = []
        for start in range(0, len(words), PASSAGE_WORDS):
            chunk = words[start:start + PASSAGE_WORDS]
            # A short tail, often a closing list of links, stays with the text before it.
            if chunks and count_words(" ".join(word for word, _ in chunk)) < MIN_SECTION_WORDS:
                chunks[-1] += chunk
            else:
                chunks.append(chunk)
        for chunk in chunks:
            if held:
                join(held, section, chunk)
                passages.append(held)
                held, held_count = None, 0
            else:
                passages.append([section.heading, chunk[0][1], [word for word, _ in chunk]])
    if held:
        # Headings without any text under them have not set a line.
        if held[1] is None:
            held[1] = entry.body_start_line
        tail = (["##"] + held[0].split() if held[0] else []) + held[2]
        if passages and len(passages[-1][2]) + len(tail) <= PASSAGE_WORDS + 2 * MIN_SECTION_WORDS:
            passages[-1][2].extend(tail)
        else:
            passages.append(held)
    # A bodiless entry must stay findable by its title and description.
    return ([(heading or "", line, " ".join(words)) for heading, line, words in passages]
            or [("", entry.body_start_line, "")])


def scan(kb_root, private_dir):
    """Every store, archive included, so filtering is purely a query-time matter."""
    documents, errors = {}, 0
    for item, visibility, archived in kbentry.iter_corpus(kb_root, private_dir, include_archive=True):
        if isinstance(item, kbentry.EntryError):
            errors += 1
            continue
        # Hashed from the parsed result, not a second read that could see a newer file.
        content = json.dumps([item.meta, item.body_start_line, item.body], sort_keys=True)
        digest = hashlib.sha256(content.encode("utf-8")).hexdigest()
        ekey = "{}/{}/{}".format(visibility, int(archived), item.slug)
        documents[ekey] = (item, visibility, archived, digest)
    return documents, errors


def delete_document(db, ekey):
    db.execute("DELETE FROM passages_fts WHERE rowid IN (SELECT id FROM passages WHERE ekey = ?)", (ekey,))
    db.execute("DELETE FROM passages WHERE ekey = ?", (ekey,))
    db.execute("DELETE FROM docs WHERE ekey = ?", (ekey,))


def add_document(db, embedder, ekey, entry, visibility, archived, digest):
    sqlite_vec = load_sqlite_vec()
    passages = split_passages(entry)
    title = entry.name or entry.slug
    vectors = embedder.documents([
        "title: {} | {} | section: {}\n{}".format(title, entry.description, heading, text)
        for heading, _, text in passages])
    tags = TAG_SEP + TAG_SEP.join(entry.tags) + TAG_SEP
    db.execute("INSERT INTO docs VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
               (ekey, digest, entry.slug, entry.name, entry.description, entry.type, entry.status,
                entry.date, entry.project, tags, visibility, int(archived), entry.path))
    meta = " ".join([entry.slug, entry.name, entry.description] + entry.tags)
    for (heading, line, text), vector in zip(passages, vectors):
        row = db.execute("INSERT INTO passages(ekey, heading, line, text, vec) VALUES(?, ?, ?, ?, ?)",
                         (ekey, heading, line, text, sqlite_vec.serialize_float32(vector))).lastrowid
        db.execute("INSERT INTO passages_fts(rowid, meta, heading, body) VALUES(?, ?, ?, ?)",
                   (row, meta, heading, text))
    return len(passages)


def refresh(db, embedder, key, kb_root, private_dir):
    """Brings the index level with the files, in one transaction. Call under the lock."""
    db.execute("BEGIN IMMEDIATE")
    initialise(db, key)
    documents, errors = scan(kb_root, private_dir)
    stored = {ekey: (digest, path) for ekey, digest, path in db.execute("SELECT ekey, hash, path FROM docs")}
    for ekey in set(stored) - set(documents):
        delete_document(db, ekey)
    changed = []
    for ekey, document in sorted(documents.items()):
        old = stored.get(ekey)
        if not old or old[0] != document[3]:
            changed.append((ekey, document))
        elif old[1] != document[0].path:
            db.execute("UPDATE docs SET path = ? WHERE ekey = ?", (document[0].path, ekey))
    if len(changed) > SLOW_BUILD_DOCUMENTS:
        note("embedding {} documents, which can take minutes".format(len(changed)))
    embedded_documents, embedded_passages = 0, 0
    for ekey, (entry, visibility, archived, digest) in changed:
        delete_document(db, ekey)
        embedded_passages += add_document(db, embedder, ekey, entry, visibility, archived, digest)
        embedded_documents += 1
    db.execute("COMMIT")
    if errors:
        note("skipped {} entries that failed to parse".format(errors))
    if os.environ.get("KB_SEMANTIC_STATS") == "1":
        note("embedded {} documents, {} passages".format(embedded_documents, embedded_passages))
    return len(documents), errors


def counts(db):
    return (db.execute("SELECT count(*) FROM docs").fetchone()[0],
            db.execute("SELECT count(*) FROM passages").fetchone()[0])


def filter_clause(args):
    """SQL over docs d. Applied inside both rankings so excluded rows take no rank."""
    clauses, values = ["1"], []
    if not args.include_archive:
        clauses.append("d.archived = 0")
    if not args.all:
        # Archiving does not imply a status, as in keyword search.
        clauses.append("(d.status = ? OR d.archived = 1)")
        values.append(args.status)
    if args.type:
        clauses.append("d.type = ?")
        values.append(args.type)
    elif not args.include_plans:
        clauses.append("d.type != 'plan'")
    if args.visibility:
        clauses.append("d.visibility = ?")
        values.append(args.visibility)
    if args.tag:
        clauses.append("instr(d.tags, ?) > 0")
        values.append(TAG_SEP + args.tag + TAG_SEP)
    if args.project:
        clauses.append("(d.project = ? OR instr(d.tags, ?) > 0)")
        values.extend([args.project, TAG_SEP + args.project + TAG_SEP])
    return " AND ".join(clauses), values


def rank_passages(db, args, query, vector):
    """{passage id: (ekey, score)} over the passages that pass the filters."""
    where, values = filter_clause(args)
    # An exact scan, not a vec0 KNN: its k would cut candidates before the filters.
    nearest = db.execute(
        "SELECT p.id, p.ekey, vec_distance_cosine(p.vec, ?) AS distance"
        " FROM passages p JOIN docs d ON d.ekey = p.ekey WHERE " + where +
        " ORDER BY distance, p.ekey, p.id", [vector] + values).fetchall()
    if args.mode == "semantic":
        return {row: (ekey, 1.0 - distance) for row, ekey, distance in nearest}
    scores = {row: (ekey, 1.0 / (RRF_K + rank)) for rank, (row, ekey, _) in enumerate(nearest, 1)}
    # Quoted alphanumeric tokens only, so no query text reaches FTS5 as syntax.
    match = " OR ".join('"{}"'.format(token) for token in re.findall(r"[A-Za-z0-9]+", query))
    if match:
        lexical = db.execute(
            "SELECT p.id FROM passages_fts JOIN passages p ON p.id = passages_fts.rowid"
            " JOIN docs d ON d.ekey = p.ekey WHERE passages_fts MATCH ? AND " + where +
            " ORDER BY bm25(passages_fts, 3.0, 1.0, 1.0), p.ekey, p.id", [match] + values)
        for rank, (row,) in enumerate(lexical, 1):
            ekey, score = scores[row]
            scores[row] = (ekey, score + 1.0 / (RRF_K + rank))
    return scores


def slug_excluded(db, args, slug):
    """True if the query names an entry that the filters leave out entirely."""
    # As in keyword search, an archived slug only counts as an entry with --include-archive.
    named = "d.slug = ?" + ("" if args.include_archive else " AND d.archived = 0")
    where, values = filter_clause(args)
    exists = db.execute("SELECT 1 FROM docs d WHERE " + named, (slug,)).fetchone()
    passes = db.execute("SELECT 1 FROM docs d WHERE " + named + " AND " + where, [slug] + values).fetchone()
    return bool(exists) and not passes


def search_index(db, args, query, vector):
    best = {}
    for row, (ekey, score) in rank_passages(db, args, query, vector).items():
        if ekey not in best or (-score, row) < (-best[ekey][0], best[ekey][1]):
            best[ekey] = (score, row)
    wanted = query.strip()

    def order(item):
        ekey, (score, _) = item
        # The whole slug or nothing: a prefix test would let -12 claim -123.
        return (ekey.split("/", 2)[2] != wanted, -score, ekey)

    results = []
    for rank, (ekey, (score, row)) in enumerate(sorted(best.items(), key=order)[:args.limit], 1):
        slug, name, description, kind, status, visibility, archived, path, line, heading, passage = db.execute(
            "SELECT d.slug, d.name, d.description, d.type, d.status, d.visibility, d.archived, d.path,"
            " p.line, p.heading, p.text FROM passages p JOIN docs d ON d.ekey = p.ekey WHERE p.id = ?",
            (row,)).fetchone()
        results.append({
            "rank": rank, "slug": slug, "name": name, "description": description, "type": kind,
            "status": status, "visibility": visibility, "archived": bool(archived), "path": path,
            "line": line, "heading": heading, "passage": passage, "score": round(score, 6)})
    return results


def print_results(results):
    for result in results:
        mark = "*" if result["visibility"] == "private" else " "
        print("{}. {}{} [{}] {}:{} # {}".format(
            result["rank"], mark, result["slug"], result["status"], result["path"], result["line"],
            result["heading"] or "(intro)"))
        passage = result["passage"] or result["description"]
        if len(passage) > PREVIEW_CHARS:
            passage = passage[:PREVIEW_CHARS].rstrip() + "..."
        print("    " + passage)


def command_search(args):
    query = " ".join(args.query)
    if not query.strip():
        raise Failure("empty query", 2)
    load_sqlite_vec()
    embedder = make_embedder()
    vector = load_sqlite_vec().serialize_float32(embedder.query(query))
    key = corpus_key(args.kb_root, args.private_dir)
    path = database_path(key)
    with locked(path), contextlib.closing(connect(path)) as db:
        refresh(db, embedder, key, args.kb_root, args.private_dir)
        db.execute("BEGIN")
        excluded = slug_excluded(db, args, query.strip())
        # No ranking then: neighbours would look like the entry that was asked for.
        results = [] if excluded else search_index(db, args, query, vector)
        db.execute("COMMIT")
    if args.json:
        # ASCII-escaped by default, so a C locale cannot break the document.
        print(json.dumps({"query": query, "mode": args.mode, "results": results}))
    else:
        print_results(results)
    if excluded:
        note('"{}" is an entry, but the active filters exclude it (try --all, or --include-plans for a plan)'
             .format(query.strip()))
    elif not results:
        note("no entry passes the filters")


def command_rebuild(args):
    load_sqlite_vec()
    # Before deleting anything: a missing model must leave the old index alone.
    embedder = make_embedder()
    key = corpus_key(args.kb_root, args.private_dir)
    path = database_path(key)
    with locked(path):
        for suffix in ("", "-journal"):
            with contextlib.suppress(FileNotFoundError):
                os.remove(path + suffix)
        with contextlib.closing(connect(path)) as db:
            _, errors = refresh(db, embedder, key, args.kb_root, args.private_dir)
            entries, passages = counts(db)
    print("rebuilt: {} entries, {} passages, {} parse errors\n{}".format(entries, passages, errors, path))


def command_status(args):
    key = corpus_key(args.kb_root, args.private_dir)
    path = database_path(key)
    print("index: {}\nmodel: {} ({} dimensions)".format(path, model_name(), DIM))
    if not os.path.exists(path):
        print("not built")
        return
    with locked(path), contextlib.closing(connect(path)) as db:
        check_meta(db, key)
        print("entries: {}\npassages: {}".format(*counts(db)))


def command_fetch_model(args):
    load_sqlite_vec()
    make_embedder(download=True)
    print("model ready: {}".format(model_name()))


def positive(text):
    value = int(text)
    if value < 1:
        raise argparse.ArgumentTypeError("must be positive")
    return value


def parse_args(argv):
    parser = argparse.ArgumentParser(prog="kb_semantic.py", allow_abbrev=False)
    commands = parser.add_subparsers(dest="command")
    commands.required = True
    corpus = argparse.ArgumentParser(add_help=False)
    corpus.add_argument("--kb-root", required=True)
    corpus.add_argument("--private-dir", required=True)

    search = commands.add_parser("search", parents=[corpus], allow_abbrev=False)
    search.set_defaults(run=command_search)
    search.add_argument("--mode", choices=("semantic", "hybrid"), required=True)
    search.add_argument("--json", action="store_true")
    search.add_argument("--limit", type=positive, default=DEFAULT_LIMIT)
    search.add_argument("--tag")
    search.add_argument("--type")
    search.add_argument("--project")
    status = search.add_mutually_exclusive_group()
    status.add_argument("--status", default="active")
    status.add_argument("--all", action="store_true")
    search.add_argument("--visibility", choices=("public", "private"))
    search.add_argument("--include-plans", action="store_true")
    search.add_argument("--include-archive", action="store_true")
    search.add_argument("query", nargs="+")

    commands.add_parser("rebuild", parents=[corpus], allow_abbrev=False).set_defaults(run=command_rebuild)
    commands.add_parser("status", parents=[corpus], allow_abbrev=False).set_defaults(run=command_status)
    commands.add_parser("fetch-model", allow_abbrev=False).set_defaults(run=command_fetch_model)
    return parser.parse_args(argv)


def main(argv=None):
    args = parse_args(argv)
    # The index holds private entry text.
    os.umask(0o077)
    try:
        args.run(args)
    except Failure as error:
        note(str(error))
        return error.code
    except sqlite3.DatabaseError as error:
        note("index error ({}) - run search-kb.sh --rebuild-semantic".format(error))
        return EXIT_BAD_INDEX
    return 0


if __name__ == "__main__":
    sys.exit(main())
