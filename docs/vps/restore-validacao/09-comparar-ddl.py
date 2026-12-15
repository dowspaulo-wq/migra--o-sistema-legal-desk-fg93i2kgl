#!/usr/bin/env python3
"""Read-only structural evidence; never certifies full recovery."""
import argparse, collections, gzip, hashlib, os, pathlib, re, subprocess, tempfile

HEADER = re.compile(rb'^-- Name: (.*); Type: ([A-Z ]+); Schema: (.*); Owner: (.*)$')
SKIP = {b'TABLE DATA', b'SEQUENCE SET', b'BLOB DATA'}
def inventory(lines):
    result = {}
    key = None
    body = []
    in_copy = False
    def finish():
        if key is not None and key[1] not in SKIP:
            if key in result:
                raise ValueError("duplicate object header")
            result[key] = hashlib.sha256(b'\n'.join(body)).hexdigest()
    for raw in lines:
        line = raw.rstrip(b'\r\n')
        if in_copy:
            if line == b'\\.':
                in_copy = False
            continue
        m = HEADER.fullmatch(line)
        if m:
            finish()
            key = (m[3], m[2], m[1], m[4])
            body = []
        elif key is not None:
            if key[1] == b'TABLE DATA' and line.startswith(b'COPY '):
                in_copy = True
            elif line and line != b'--' and not line.startswith(b'\\unrestrict '):
                body.append(line)
    if in_copy:
        raise ValueError("unterminated COPY")
    finish()
    if not any(k[1] == b'TABLE' for k in result):
        raise ValueError("no table headers")
    return result

def compare(a,b):
    counts = collections.Counter()
    for k in a.keys() | b.keys():
        status = 'extra' if k not in a else 'missing' if k not in b else 'equal' if a[k]==b[k] else 'different'
        counts[(k[1].decode('ascii'),status)] += 1
    return counts

def detail(a,b):
    # Owner-independent identity; ambiguous identities remain unresolved.
    left=collections.defaultdict(list)
    right=collections.defaultdict(list)
    for k in a:
        left[k[:3]].append(k)
    for k in b:
        right[k[:3]].append(k)
    for ident in sorted(left.keys() | right.keys()):
        x,y=left[ident],right[ident]
        if len(x)>1 or len(y)>1:
            status='IDENTIDADE AMBIGUA'
        elif not x:
            status='ADICIONAL'
        elif not y:
            status='AUSENTE NO INVENTARIO'
        elif x[0][3]!=y[0][3]:
            status='PROPRIETARIO DIFERENTE; DDL A REVISAR'
        elif a[x[0]]!=b[y[0]]:
            status='DDL TEXTUAL DIFERENTE'
        else:
            continue
        # Metadata only, no SQL bodies or row values.
        yield status+' | '+repr(tuple(v.decode('utf-8','replace') for v in ident))

def self_test():
    sample = b'-- Name: t; Type: TABLE; Schema: public; Owner: postgres\n--\nCREATE TABLE public.t (id integer);\n-- Name: t; Type: TABLE DATA; Schema: public; Owner: postgres\nCOPY public.t (id) FROM stdin;\n1\n\\.\n'
    a=inventory(sample.splitlines())
    assert len(a)==1
    assert compare(a,a)[('TABLE','equal')]==1
    b=inventory(sample.replace(b'id integer',b'id bigint').splitlines())
    assert compare(a,b)[('TABLE','different')]==1
    assert list(detail(a,a))==[]
    assert 'DDL TEXTUAL DIFERENTE' in next(detail(a,b))
    changed={k[:3]+(b'other_owner',):v for k,v in a.items()}
    assert 'PROPRIETARIO DIFERENTE' in next(detail(a,changed))
    assert 'AUSENTE NO INVENTARIO' in next(detail(a,{}))
    assert compare(a,{})[('TABLE','missing')]==1
    assert compare({},a)[('TABLE','extra')]==1
    try:
        inventory(sample.splitlines()+sample.splitlines())
    except ValueError:
        pass
    else:
        raise AssertionError('duplicate accepted')
    try:
        inventory([b'garbage'])
    except ValueError:
        pass
    else:
        raise AssertionError("empty inventory accepted")
    print("Synthetic parser tests OK")

def main():
    p=argparse.ArgumentParser()
    p.add_argument('--self-test',action='store_true')
    p.add_argument('--backup',type=pathlib.Path)
    p.add_argument('--container')
    a=p.parse_args()
    if a.self_test:
        self_test()
        return
    if not a.backup or not a.container or not re.fullmatch(r'dpsjur-restore-final-run-[0-9]{8}_[0-9]{6}_[a-f0-9]+',a.container):
        p.error("explicit backup and laboratory container required")
    os.umask(0o077)
    root=pathlib.Path.home()/'dpsjur-auditoria'
    backup=a.backup.resolve(strict=True)
    if root.resolve() not in backup.parents or backup.stat().st_mode & 0o077 or root.stat().st_mode & 0o077:
        raise ValueError("private backup directory required")
    side=pathlib.Path(str(backup)+'.sha256')
    expected=side.read_text().split()[0]
    with backup.open('rb') as f:
        actual=hashlib.file_digest(f,'sha256').hexdigest()
    if actual!=expected:
        raise ValueError("backup hash mismatch")
    with gzip.open(backup,'rb') as f:
        origin=inventory(f)
    env={k:v for k,v in os.environ.items() if k not in ('DOCKER_HOST','DOCKER_CONTEXT','DOCKER_TLS_VERIFY','DOCKER_CERT_PATH')}
    docker=['/usr/bin/docker','--host','unix:///var/run/docker.sock']
    def run(args):
        return subprocess.run(docker+args,env=env,check=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=180).stdout
    state=run(['inspect','--format','{{.State.Running}} {{.Config.Image}}',a.container]).strip()
    if state!=b'true supabase/postgres:15.8.1.085':
        raise ValueError("unexpected laboratory container")
    network=run(['inspect','--format','{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}',a.container]).decode().split()
    if network != ['dpsjur-restore-net-run-20261207_222600_75f67b'] or run(['network','inspect','--format','{{.Internal}}',network[0]]).strip()!=b'true':
        raise ValueError('laboratory network not isolated')
    dump=run(['exec',a.container,'sh','-c','PGPASSWORD="$POSTGRES_PASSWORD" PGOPTIONS="-c default_transaction_read_only=on" pg_dump -w -U supabase_admin -d postgres --schema-only'])
    dest=inventory(dump.split(b'\n'))
    counts=compare(origin,dest)
    probes=run(['exec',a.container,'sh','-c','PGPASSWORD="$POSTGRES_PASSWORD" PGOPTIONS="-c default_transaction_read_only=on" psql -X -q -w -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -At -c "SELECT count(*) FROM pg_catalog.pg_roles WHERE rolname IN (\x27supabase_functions_admin\x27,\x27supabase_realtime_admin\x27);"'])
    if probes.strip() not in (b'0',b'1',b'2'):
        raise ValueError('unexpected probe result')
    coverage=collections.Counter(k[0].decode('ascii') for k in origin if k[1]==b'TABLE')
    if any(coverage[schema]!=n for schema,n in [('public',20),('auth',20),('storage',10)]):
        raise ValueError('unexpected source table coverage')
    with tempfile.NamedTemporaryFile(mode='w',encoding='utf-8',prefix='estrutura-',suffix='.txt',dir=root,delete=False) as report:
        report.write('NÃO COMPROVADO — comparação textual de blocos DDL, não equivalência semântica.\n')
        for schema,n in sorted(coverage.items()):
            report.write(f'Origem: {schema}: {n} tabelas\n')
        for (kind,status),n in sorted(counts.items()):
            report.write(f'{kind}: {status}: {n}\n')
        report.write('\nDivergencias nominais (metadados; nao equivalencia semantica):\n')
        for item in detail(origin,dest):
            report.write(item+'\n')
        report.write('Roles investigadas presentes: '+probes.decode().strip()+'/2\n')
        report.write('Pendentes: roles globais, valores de sequências, objetos internos de extensões, análise dos 33 erros, Storage físico e testes funcionais.\n')
        name=report.name
    print(pathlib.Path(name).read_text())
    print('Relatório:',name)
    raise SystemExit(80)

if __name__=='__main__':
    try:
        main()
    except Exception as exc:
        print('NÃO COMPROVADO — falha:',type(exc).__name__)
        raise SystemExit(80)
