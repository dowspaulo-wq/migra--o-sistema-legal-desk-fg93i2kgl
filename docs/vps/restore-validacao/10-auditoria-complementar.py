#!/usr/bin/env python3
"""Complemento somente leitura do laboratório Banco A de 07/12/2026.
Não certifica equivalência semântica, roles globais, Storage ou recuperação integral.
"""
import argparse
import collections
import gzip
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import tempfile
import unittest
from unittest.mock import patch

CASO = "20261207_222600_75f67b"
CONTAINER = "dpsjur-restore-final-run-" + CASO
NETWORK = "dpsjur-restore-net-run-" + CASO
BACKUP = "sbjur_backup_2026-12-07_030001-run-20261207_090501_88d70d.sql.gz"
COVERAGE = {"_realtime": 3, "auth": 20, "public": 20, "realtime": 8, "storage": 10, "supabase_functions": 2}
HEADER = re.compile(r'^-- (?:Data for )?Name: (.*); Type: ([A-Z ]+); Schema: (.*); Owner: (.*)$')
IDENT = r'(?:[a-z_][a-z0-9_$]*|"(?:[^"]|"")+")'
QUAL = IDENT + r'\.' + IDENT
COPY = re.compile(r'^COPY (' + QUAL + r') \((' + IDENT + r'(?:, ' + IDENT + r')*)\) FROM stdin;$')
SEQ = re.compile(r"^SELECT pg_catalog\.setval\('((?:[^']|'')+)', (-?\d+), (true|false)\);$")
ROLES = ("supabase_functions_admin", "supabase_realtime_admin")


def unquote(value):
    return value[1:-1].replace('""', '"') if value.startswith('"') else value


def qual(value):
    m = re.fullmatch('(' + IDENT + r')\.(' + IDENT + ')', value)
    if not m:
        raise ValueError("unsupported qualified identifier")
    return tuple(unquote(v) for v in m.groups())


def quoted(value):
    return '"' + value.replace('"', '""') + '"'


def qualified(key):
    return '.'.join(quoted(x) for x in key)


def fingerprint(lines):
    # Compare an order-independent multiset, preserving duplicate rows.
    # Only per-row hashes are retained in RAM, never printed.
    items = sorted(hashlib.sha256(line).digest() for line in lines)
    digest = hashlib.sha256()
    for item in items:
        digest.update(item)
    return len(items), digest.digest()


def parse(lines, schema_only=False):
    tables, sequences, grants, copies, seqsets = set(), set(), {}, {}, {}
    header, body, pending = None, [], False
    encoding = False

    def finish():
        nonlocal pending
        if header is None:
            return
        name, kind, schema, owner = header
        key = (schema, name)
        if kind in ("TABLE", "SEQUENCE"):
            target = tables if kind == "TABLE" else sequences
            if key in target:
                raise ValueError("duplicate DDL identity")
            target.add(key)
        elif kind in ("ACL", "DEFAULT ACL"):
            key = (schema, kind, name, owner)
            if key in grants or not body:
                raise ValueError("duplicate or empty ACL block")
            grants[key] = hashlib.sha256(b'\n'.join(body)).digest()
        elif kind == "TABLE DATA" and pending:
            raise ValueError("missing COPY")
        elif kind == "SEQUENCE SET" and pending:
            raise ValueError("missing sequence value")

    it = iter(lines)
    for raw in it:
        line = raw.removesuffix(b'\n')
        # Never decode or interpret the contents of COPY rows as SQL.
        if line == b"SET client_encoding = 'UTF8';":
            encoding = True
        m = HEADER.fullmatch(line.decode('utf-8', 'strict'))
        if m:
            finish()
            header, body = m.groups(), []
            pending = header[1] in ("TABLE DATA", "SEQUENCE SET")
            continue
        if line.startswith(b'COPY ') and (header is None or header[1] != 'TABLE DATA'):
            raise ValueError("COPY without TABLE DATA header")
        if not header:
            continue
        name, kind, schema, owner = header
        if kind == "TABLE DATA" and line.startswith(b'COPY '):
            m = COPY.fullmatch(line.decode('utf-8'))
            if not pending or not m:
                raise ValueError("unsupported COPY")
            key = qual(m[1])
            if key != (schema, name) or key in copies:
                raise ValueError("COPY identity mismatch")
            cols = tuple(unquote(x) for x in re.findall(IDENT, m[2]))
            if not cols or len(set(cols)) != len(cols):
                raise ValueError("ambiguous COPY columns")

            def data_rows():
                for row in it:
                    if row == b'\\.\n' or row == b'\\.':
                        return
                    if not row.endswith(b'\n'):
                        raise ValueError("truncated COPY row")
                    yield row
                raise ValueError("unterminated COPY")
            copies[key] = (cols, fingerprint(data_rows()))
            pending = False
        elif kind == "SEQUENCE SET" and line.startswith(b'SELECT '):
            m = SEQ.fullmatch(line.decode('utf-8'))
            if not pending or not m:
                raise ValueError("unsupported sequence SET")
            key = qual(m[1].replace("''", "'"))
            if key != (schema, name) or key in seqsets:
                raise ValueError("sequence identity mismatch")
            seqsets[key] = (int(m[2]), m[3] == "true")
            pending = False
        elif kind in ("ACL", "DEFAULT ACL"):
            if line and not line.startswith((b'--', b'\\unrestrict ')):
                body.append(line)
    finish()
    if not encoding or not tables:
        raise ValueError("missing encoding or table inventory")
    if set(copies) - tables or set(seqsets) - sequences:
        raise ValueError("data without corresponding DDL")
    if schema_only and (copies or seqsets):
        raise ValueError("unexpected data in schema-only export")
    return tables, sequences, grants, copies, seqsets


def compare_maps(a, b):
    return collections.Counter(
        "ADICIONAL" if k not in a else "AUSENTE" if k not in b else
        "IGUAL" if a[k] == b[k] else "DIFERENTE" for k in a.keys() | b.keys()
    )


def private(path, directory=False):
    s = path.stat()
    if s.st_uid != os.getuid() or s.st_mode & 0o077:
        raise ValueError("nonprivate evidence")
    if not (stat.S_ISDIR(s.st_mode) if directory else stat.S_ISREG(s.st_mode)):
        raise ValueError("unexpected evidence type")


def sha(path):
    with path.open('rb') as f:
        return hashlib.file_digest(f, 'sha256').hexdigest()


class Lab:
    def __init__(self):
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("DOCKER_")}
        self.docker = ['/usr/bin/docker', '--host', 'unix:///var/run/docker.sock']
        info = self.run(['inspect', '--format',
                         '{{.Id}} {{.State.Running}} {{.Config.Image}} {{.Name}}',
                         CONTAINER]).decode().split()
        if len(info) != 4 or not re.fullmatch(r'[0-9a-f]{64}', info[0]) or info[1:] != [
            'true', 'supabase/postgres:15.8.1.085', '/' + CONTAINER
        ]:
            raise ValueError("wrong laboratory container")
        self.id = info[0]
        nets = self.run(['inspect', '--format',
                         '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}',
                         self.id]).decode().split()
        if nets != [NETWORK] or self.run(['network', 'inspect', '--format',
                                        '{{.Internal}}', NETWORK]).strip() != b'true':
            raise ValueError("nonisolated network")

    def run(self, args, output=None):
        # Never forward subprocess stderr or credentials to the report.
        result = subprocess.run(self.docker + args, env=self.env,
                                stdout=subprocess.PIPE if output is None else output,
                                stderr=subprocess.DEVNULL, timeout=240, check=True)
        return result.stdout

    def sql(self, sql, output=None):
        return self.run(['exec', self.id, 'sh', '-c',
            'PGPASSWORD="$POSTGRES_PASSWORD" PGCLIENTENCODING=UTF8 '
            'PGOPTIONS="-c default_transaction_read_only=on -c statement_timeout=180000 '
            '-c lock_timeout=10000 -c timezone=UTC -c datestyle=ISO,YMD '
            '-c intervalstyle=postgres -c extra_float_digits=3 -c bytea_output=hex" '
            'psql -X -q -w -A -t -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -c "$1"',
            'audit', sql], output)

    def scalar_json(self, sql):
        return json.loads(self.sql(sql).decode())

    def schema(self, output):
        self.run(['exec', self.id, 'sh', '-c',
            'PGPASSWORD="$POSTGRES_PASSWORD" PGCLIENTENCODING=UTF8 '
            'PGOPTIONS="-c default_transaction_read_only=on -c lock_timeout=10000" '
            'pg_dump -w -U supabase_admin -d postgres --schema-only'], output)

    def rows(self, key, cols, root):
        sql = 'COPY (SELECT ' + ', '.join(quoted(c) for c in cols) + ' FROM ONLY ' + qualified(key) + ') TO STDOUT'
        # Linux unlinked private temporary file; no persistent record values.
        with tempfile.TemporaryFile(dir=root) as tmp:
            self.sql(sql, tmp)
            tmp.seek(0)
            return fingerprint(tmp)



def error_groups(lines):
    groups = collections.Counter()
    for line in lines:
        # Count primary error lines, not DETAIL/HINT/CONTEXT or arbitrary SQL.
        if not re.match(rb'^(?:psql:.*?:\s*)?(?:ERROR|ERRO):', line):
            continue
        lower = line.lower()
        if b'supabase_realtime_admin' in lower:
            kind = 'ROLE REALTIME'
        elif b'supabase_functions_admin' in lower:
            kind = 'ROLE FUNCTIONS'
        elif b'pg_net' in lower:
            kind = 'PG_NET'
        elif b'graphql' in lower:
            kind = 'GRAPHQL'
        elif b'users_pkey' in lower:
            kind = 'USERS_PKEY'
        elif b'schema "net"' in lower:
            kind = 'SCHEMA NET'
        elif b'schema "storage"' in lower and (b'already exists' in lower or b'existe' in lower):
            kind = 'STORAGE JA EXISTE'
        elif b'schema "storage"' in lower:
            kind = 'STORAGE OUTRO'
        else:
            kind = 'NAO CLASSIFICADO'
        groups[kind] += 1
    return groups


def log_evidence(root, report):
    path = root / 'logs' / ('restauracao-' + CONTAINER + '-run-' + CASO + '.log')
    try:
        if path.is_symlink() or path.parent.is_symlink():
            raise ValueError("symlinked log")
        private(path.parent, True)
        private(path)
        with path.open('rb') as f:
            groups = error_groups(f)
        for kind, count in sorted(groups.items()):
            report(f"LOG ERRO {kind} | {count}")
        report(f"LOG ERROS PRIMARIOS: {sum(groups.values())}/33 esperados; nenhum inocentado.")
        if sum(groups.values()) != 33:
            report("LOG: contagem nao coincide com relato anterior; revisar cobertura.")
    except (OSError, ValueError):
        report("LOG: arquivo original nao acessivel ou nao privado; 33 erros continuam sem recontagem.")


def audit(root, backup, report):
    private(root, True)
    private(backup.parent, True)
    private(backup)
    side = backup.with_name(backup.name + '.sha256')
    private(side)
    expected = side.read_text().split()[0]
    if not re.fullmatch('[a-f0-9]{64}', expected) or sha(backup) != expected:
        raise ValueError("backup hash mismatch")
    with gzip.open(backup, 'rb') as f:
        tables, sequences, acls, copies, seqsets = parse(f)
    if collections.Counter(s for s, _ in tables) != COVERAGE:
        raise ValueError("unexpected source table coverage")
    # The 50 previously compared application/auth/storage tables must all have
    # source COPY blocks. A parser missing data headers must not appear successful.
    for schema in ("public", "auth", "storage"):
        if sum(1 for s, _ in copies if s == schema) != COVERAGE.get(schema, 0):
            raise ValueError("missing expected COPY coverage")
    lab = Lab()
    if lab.sql("SELECT current_setting('transaction_read_only')").strip() != b'on':
        raise ValueError("read-only mode not confirmed")
    with tempfile.TemporaryFile(dir=root) as tmp:
        lab.schema(tmp)
        tmp.seek(0)
        dtables, dseq, dacls, _, _ = parse(tmp, schema_only=True)
    kinds = lab.scalar_json(
        "SELECT coalesce(json_agg(json_build_array(n.nspname,c.relname,c.relkind)), '[]'::json) "
        "FROM pg_catalog.pg_class c JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace "
        "WHERE c.relkind IN ('r','p','f') AND n.nspname IN "
        "('_realtime','auth','public','realtime','storage','supabase_functions')"
    )
    kinds = {(s, t): k for s,t,k in kinds}
    counts = collections.Counter()
    for key in sorted(tables):
        if key not in dtables:
            status = "AUSENTE NO DDL"
        elif key not in kinds:
            status = "AUSENTE NO CATALOGO"
        elif key not in copies:
            status = "SEM COPY NO DUMP (PARTICIONADA)" if kinds[key] == 'p' else "SEM COPY NO DUMP (NAO COMPARADA)"
        elif kinds[key] != 'r':
            status = "TIPO DE RELACAO NAO SUPORTADO"
        else:
            try:
                cols, source = copies[key]
                dest = lab.rows(key, cols, root)
                status = "COPY IGUAL" if source == dest else "COPY DIFERENTE"
                report(f"TABELA {qualified(key)} | {status} | origem={source[0]} destino={dest[0]}")
                counts[(key[0],status)] += 1
                continue
            except (subprocess.SubprocessError, ValueError, OSError):
                status = "CONSULTA FALHOU"
        report(f"TABELA {qualified(key)} | {status}")
        counts[(key[0],status)] += 1
    for (schema, status), n in sorted(counts.items()):
        report(f"RESUMO TABELAS {schema} | {status} | {n}")
    report(f"Tabelas nominais: origem={len(tables)} destino={len(dtables)} ausentes={len(tables-dtables)} adicionais={len(dtables-tables)}")
    for kind in ("ACL", "DEFAULT ACL"):
        by_schema = sorted({k[0] for k in acls.keys() | dacls.keys() if k[1] == kind})
        for scope in by_schema:
            a = {k:v for k,v in acls.items() if k[:2] == (scope, kind)}
            b = {k:v for k,v in dacls.items() if k[:2] == (scope, kind)}
            report(f"{kind} {scope} (identidade inclui proprietario) | {dict(sorted(compare_maps(a,b).items()))}")
    for key in sorted(sequences):
        if key not in dseq:
            status = "AUSENTE"
        elif key not in seqsets:
            status = "SEM SETVAL NO DUMP"
        else:
            try:
                value = lab.scalar_json("SELECT json_build_array(last_value,is_called) FROM " + qualified(key))
                if not isinstance(value, list) or len(value)!=2 or type(value[0]) is not int or type(value[1]) is not bool:
                    raise ValueError("bad sequence response")
                status = "IGUAL" if tuple(value) == seqsets[key] else "DIFERENTE"
            except (subprocess.SubprocessError, ValueError, OSError):
                status = "CONSULTA FALHOU"
        report(f"SEQUENCIA {qualified(key)} | {status}")
    report(f"Sequencias adicionais: {len(dseq-sequences)}")
    probes = lab.scalar_json("""SELECT json_build_object(
        'roles', (SELECT coalesce(json_agg(rolname ORDER BY rolname),'[]'::json)
                  FROM pg_catalog.pg_roles WHERE rolname IN ('supabase_functions_admin','supabase_realtime_admin')),
        'pk_auth_users', (SELECT count(*) FROM pg_catalog.pg_constraint WHERE conrelid=to_regclass('auth.users') AND contype='p'),
        'fk_auth_users', (SELECT count(*) FROM pg_catalog.pg_constraint WHERE confrelid=to_regclass('auth.users') AND contype='f'),
        'storage_schema', to_regnamespace('storage') IS NOT NULL,
        'pg_net', EXISTS(SELECT 1 FROM pg_catalog.pg_extension WHERE extname='pg_net'),
        'net_schema', to_regnamespace('net') IS NOT NULL,
        'graphql_signature', to_regprocedure('graphql_public.graphql(text,text,jsonb,jsonb)') IS NOT NULL,
        'http_request', to_regprocedure('supabase_functions.http_request()') IS NOT NULL,
        'functions_containing_net_reference', (SELECT count(*) FROM pg_catalog.pg_proc WHERE lower(prosrc) LIKE '%net.%')
    )""")
    report("PROVAS CATALOGO (nao classificam erros como inofensivos): " + json.dumps(probes, sort_keys=True))
    log_evidence(root, report)
    if sha(backup) != expected:
        raise ValueError("backup changed during audit")
    report("Hash do backup conferido antes e depois: OK")
    report("Limites: igualdade COPY textual normalizada apenas pela ordem; NULL, valores e duplicatas preservados na comparacao.")
    report("ACL textual por proprietario; nao equivale a permissoes efetivas. Sem prova de consistencia entre sessoes, roles globais, Storage fisico ou testes funcionais.")
    report("33 erros anteriores continuam pendentes de justificativa individual; agrupamento nao prova inocuidade.")
    report("VEREDITO BANCO A: NÃO COMPROVADO para recuperacao integral. BANCO B (PG18): FORA DO ESCOPO.")


class Tests(unittest.TestCase):
    sample = b"""SET client_encoding = 'UTF8';
-- Name: t; Type: TABLE; Schema: public; Owner: postgres
CREATE TABLE public.t (a text);
-- Name: s; Type: SEQUENCE; Schema: public; Owner: postgres
CREATE SEQUENCE public.s;
-- Data for Name: t; Type: TABLE DATA; Schema: public; Owner: postgres
COPY public.t (a) FROM stdin;
-- Name: fake; Type: TABLE; Schema: public; Owner: postgres
\\N
\\N
\\.
-- Name: s; Type: SEQUENCE SET; Schema: public; Owner: postgres
SELECT pg_catalog.setval('public.s', 100, true);
-- Name: DEFAULT PRIVILEGES FOR TABLES; Type: DEFAULT ACL; Schema: public; Owner: postgres
ALTER DEFAULT PRIVILEGES FOR ROLE postgres GRANT SELECT ON TABLES TO anon;
-- Name: DEFAULT PRIVILEGES FOR TABLES; Type: DEFAULT ACL; Schema: public; Owner: owner2
ALTER DEFAULT PRIVILEGES FOR ROLE owner2 GRANT SELECT ON TABLES TO anon;
"""
    def parsed(self, raw=None):
        return parse((self.sample if raw is None else raw).splitlines(keepends=True))

    def test_data_and_roles(self):
        tables, seq, grants, copies, seqsets = self.parsed()
        self.assertEqual(tables, {('public','t')})
        self.assertEqual(copies[('public','t')][1][0],3)
        self.assertEqual(len(grants),2)
        self.assertEqual(seqsets[('public','s')],(100,True))
        self.assertEqual(compare_maps(grants, grants), {'IGUAL':2})

    def test_order_and_duplicates(self):
        self.assertEqual(fingerprint([b'1\n',b'2\n']), fingerprint([b'2\n',b'1\n']))
        self.assertNotEqual(fingerprint([b'1\n',b'1\n']), fingerprint([b'1\n',b'2\n']))
        self.assertNotEqual(fingerprint([b'\\N\n']), fingerprint([b'\n']))

    def test_missing_or_invalid(self):
        for sample in (self.sample.replace(b'\\.\n',b''), self.sample.replace(b'COPY public.t',b'COPY public.z'),
                       self.sample.replace(b'-- Data for Name: t; Type: TABLE DATA;',b'-- invalid header;'),
                       self.sample.replace(b'SELECT pg_catalog.setval',b'SELECT unknown'),
                       self.sample.replace(b"SET client_encoding = 'UTF8';", b''),
                       self.sample + self.sample):
            with self.assertRaises(ValueError):
                self.parsed(sample)

    def test_quoted(self):
        self.assertEqual(qual('public."a.b"'),('public','a.b'))
        self.assertEqual(qualified(('public','a"b')), '"public"."a""b"')
        self.assertIsNotNone(COPY.fullmatch('COPY public."t name" ("a,b", c) FROM stdin;'))

    def test_default_acl_not_ambiguous(self):
        _,_,g,_,_=self.parsed()
        h=dict(g); h.pop(next(iter(h)))
        self.assertEqual(compare_maps(g,h),{'IGUAL':1,'AUSENTE':1})
        changed=self.parsed(self.sample.replace(b'GRANT SELECT',b'GRANT INSERT'))[2]
        self.assertEqual(compare_maps(g,changed),{'DIFERENTE':2})

    def test_log_grouping(self):
        lines = [b'ERROR: role "supabase_realtime_admin" does not exist\n',
                 b'psql:<stdin>:10: ERROR: extension "pg_net" is not available\n',
                 b'ERROR: schema "storage" already exists\n',
                 b'DETAIL: avoid printing raw values\n',
                 b'ERROR: arbitrary secret value\n']
        self.assertEqual(error_groups(lines), {
            'ROLE REALTIME':1, 'PG_NET':1, 'STORAGE JA EXISTE':1,
            'NAO CLASSIFICADO':1})

    def test_audit_fixture_and_missing_evidence(self):
        fixture = self
        class FakeLab:
            def sql(self, sql):
                assert sql == "SELECT current_setting('transaction_read_only')"
                return b'on\n'
            def schema(self, output):
                # No row data or sequence values in the destination schema dump.
                output.write(fixture.sample.split(b'-- Data for Name: t; Type: TABLE DATA;')[0] +
                    b'-- Name: DEFAULT PRIVILEGES FOR TABLES;' +
                    fixture.sample.split(b'-- Name: DEFAULT PRIVILEGES FOR TABLES;',1)[1])
            def scalar_json(self, sql):
                if 'json_agg(json_build_array' in sql:
                    return [['public','t','r']]
                if 'last_value,is_called' in sql:
                    return [100,True]
                return {'roles':[]}
            def rows(self, key, cols, root):
                assert key == ('public','t') and cols == ('a',)
                return fixture.parsed()[3][key][1]
        with tempfile.TemporaryDirectory() as dirname:
            root = Path(dirname)
            b = root / 'fixture.gz'
            with gzip.open(b,'wb') as f:
                f.write(self.sample)
            b.chmod(0o600)
            side = root / 'fixture.gz.sha256'
            side.write_text(sha(b)+'\n')
            side.chmod(0o600)
            lines=[]
            with patch(__name__+'.Lab', FakeLab), patch(__name__+'.COVERAGE', {'public':1}):
                audit(root,b,lines.append)
                self.assertTrue(any('COPY IGUAL' in l for l in lines))
                self.assertTrue(any('SEQUENCIA "public"."s" | IGUAL' in l for l in lines))
                self.assertTrue(any('LOG: arquivo original' in l for l in lines))
                self.assertTrue(any('VEREDITO BANCO A: NÃO COMPROVADO' in l for l in lines))
                side.write_text('0'*64+'\n')
                with self.assertRaises(ValueError):
                    audit(root,b,lines.append)


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--self-test', action='store_true')
    p.add_argument('--run', action='store_true')
    a = p.parse_args()
    if a.self_test == a.run:
        p.error("use exactly --self-test or --run")
    if a.self_test:
        suite = unittest.defaultTestLoader.loadTestsFromTestCase(Tests)
        return 0 if unittest.TextTestRunner(verbosity=2).run(suite).wasSuccessful() else 1
    os.umask(0o077)
    root = Path.home() / 'dpsjur-auditoria'
    try:
        if root.is_symlink():
            raise ValueError("symlinked root")
        private(root, True)
        backup = root / 'backups' / BACKUP
        if backup.is_symlink() or backup.parent.is_symlink() or backup.with_name(backup.name+'.sha256').is_symlink():
            raise ValueError("symlinked evidence")
        with tempfile.NamedTemporaryFile(mode='w', encoding='utf-8', prefix='complemento-banco-a-', suffix='.txt',
                                         dir=root, delete=False) as f:
            def report(line):
                f.write(line+'\n')
                f.flush()
                print(line, flush=True)
            report("BANCO A — auditoria complementar somente leitura de 07/12/2026.")
            try:
                audit(root, backup, report)
            except Exception as exc:
                report("NÃO COMPROVADO — auditoria interrompida: " + type(exc).__name__)
            print("Relatorio:", f.name)
    except Exception as exc:
        print("NÃO COMPROVADO — preliminares: " + type(exc).__name__)
    # Intentionally not a positive recovery verdict.
    return 80


if __name__ == '__main__':
    raise SystemExit(main())
