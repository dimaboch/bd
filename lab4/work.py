import argparse
import getpass
import os
import subprocess
import sys

import psycopg2
from psycopg2.extensions import ISOLATION_LEVEL_AUTOCOMMIT, make_dsn


def read_sql_file(path: str) -> str:
    lines = []
    with open(path, "r", encoding="utf-8") as f:
        for line in f:
            if line.lstrip().startswith("\\"):
                continue
            lines.append(line)
    return "".join(lines)


def main():
    parser = argparse.ArgumentParser(
        description="Пересоздать БД PostgreSQL и загрузить schema/seed/test-data."
    )
    parser.add_argument("--host", default=os.getenv("PGHOST", "localhost"))
    parser.add_argument("--port", default=os.getenv("PGPORT", "5432"))
    parser.add_argument("--user", default=os.getenv("PGUSER", "postgres"))
    parser.add_argument("--password", default=os.getenv("PGPASSWORD"))
    parser.add_argument("--dbname", default="rental_db")
    parser.add_argument("--schema", default="schema.sql")
    parser.add_argument("--seed", default="seed.sql")
    parser.add_argument("--generate", default="generate_test.py")
    parser.add_argument("--skip-generate", action="store_true")
    args = parser.parse_args()

    password = args.password
    if not password:
        password = getpass.getpass(f"Enter password for user {args.user}: ")

    base = dict(host=args.host, port=args.port, user=args.user, password=password)

    print(f"DROP DATABASE {args.dbname}")
    admin = psycopg2.connect(dbname="postgres", **base)
    admin.set_isolation_level(ISOLATION_LEVEL_AUTOCOMMIT)
    with admin.cursor() as cur:
        cur.execute(f'DROP DATABASE IF EXISTS "{args.dbname}"')

    print(f"CREATE DATABASE {args.dbname}")
    with admin.cursor() as cur:
        cur.execute(f'CREATE DATABASE "{args.dbname}"')
    admin.close()

    print(f"APPLY {args.schema}")
    conn = psycopg2.connect(dbname=args.dbname, **base)
    try:
        with conn.cursor() as cur:
            cur.execute(read_sql_file(args.schema))
        conn.commit()

        print(f"APPLY {args.seed}")
        with conn.cursor() as cur:
            cur.execute(read_sql_file(args.seed))
        conn.commit()
    except Exception as e:
        conn.rollback()
        print(f"ERROR: {e}", file=sys.stderr)
        sys.exit(1)
    finally:
        conn.close()

    if args.skip_generate:
        print("SKIPPED generation")
    else:
        print("GENERATE test data")
        dsn = make_dsn(dbname=args.dbname, **base)
        result = subprocess.run([sys.executable, args.generate, "--dsn", dsn])
        if result.returncode != 0:
            print("ERROR: generate_test.py failed", file=sys.stderr)
            sys.exit(1)

    print("DONE")


if __name__ == "__main__":
    main()
