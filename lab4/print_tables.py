import argparse
import getpass
import os

import psycopg2


TABLES = [
    "legal_entity", "individual", "position", "manufacturer", "renter",
    "employee", "price_list", "product", "product_price_list_entry",
    "rental_document", "payment_document",
]


def fmt(val) -> str:
    return "NULL" if val is None else str(val)


def print_table(cur, table: str, limit: int | None):
    print()
    print(f"===== {table} =====")

    query = f"SELECT * FROM {table}"
    if limit:
        query += f" LIMIT {limit}"
    cur.execute(query)
    headers = [d[0] for d in cur.description]
    rows = cur.fetchall()

    if rows:
        widths = [len(h) for h in headers]
        for row in rows:
            for i, val in enumerate(row):
                widths[i] = max(widths[i], len(fmt(val)))

        print(" | ".join(h.ljust(widths[i]) for i, h in enumerate(headers)))
        print("-+-".join("-" * w for w in widths))
        for row in rows:
            print(" | ".join(fmt(v).ljust(widths[i]) for i, v in enumerate(row)))
    else:
        print("(empty)")

    cur.execute(f"SELECT count(*) FROM {table}")
    print(f"-- rows: {cur.fetchone()[0]}")


def main():
    parser = argparse.ArgumentParser(description="Печать всех таблиц БД rental_db.")
    parser.add_argument("--host", default=os.getenv("PGHOST", "localhost"))
    parser.add_argument("--port", default=os.getenv("PGPORT", "5432"))
    parser.add_argument("--user", default=os.getenv("PGUSER", "postgres"))
    parser.add_argument("--password", default=os.getenv("PGPASSWORD"))
    parser.add_argument("--dbname", default="rental_db")
    parser.add_argument("--limit", type=int, default=None,
                        help="Максимум строк на таблицу (по умолчанию — все)")
    parser.add_argument("--tables", nargs="*", default=TABLES,
                        help="Список таблиц (по умолчанию — все)")
    args = parser.parse_args()

    password = args.password
    if not password:
        password = getpass.getpass(f"Enter password for user {args.user}: ")

    conn = psycopg2.connect(
        host=args.host, port=args.port, user=args.user,
        password=password, dbname=args.dbname,
    )
    conn.autocommit = True
    try:
        with conn.cursor() as cur:
            for table in args.tables:
                try:
                    print_table(cur, table, args.limit)
                except Exception as e:
                    print(f"FAILED: {table} -> {e}")
    finally:
        conn.close()


if __name__ == "__main__":
    main()