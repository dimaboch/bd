"""Запуск отчетов из queries.sql: python lab5/run_queries.py --dbname rental_db."""

import argparse
import csv
import getpass
import os
from pathlib import Path
import re
import sys

import psycopg2


def load_queries(path):
    text = path.read_text(encoding="utf-8-sig")
    markers = list(re.finditer(r"^-- QUERY ([1-5]):\s*(.*)$", text, re.MULTILINE))
    if [int(m.group(1)) for m in markers] != [1, 2, 3, 4, 5]:
        raise ValueError("В SQL-файле ожидаются пять разделов -- QUERY 1: ... -- QUERY 5:")
    result = []
    for index, marker in enumerate(markers):
        end = markers[index + 1].start() if index + 1 < len(markers) else len(text)
        sql = text[marker.end():end].strip()
        if not sql:
            raise ValueError(f"Пустой запрос {marker.group(1)}")
        result.append((int(marker.group(1)), marker.group(2).strip(), sql))
    return result


def print_table(headers, rows, emit=print):
    values = [["NULL" if value is None else str(value) for value in row] for row in rows]
    widths = [max([len(h)] + [len(row[i]) for row in values]) for i, h in enumerate(headers)]
    emit(" | ".join(h.ljust(widths[i]) for i, h in enumerate(headers)))
    emit("-+-".join("-" * width for width in widths))
    for row in values:
        emit(" | ".join(value.ljust(widths[i]) for i, value in enumerate(row)))
    emit(f"Строк: {len(rows)}")


def main():
    parser = argparse.ArgumentParser(description="Выполнить пять отчетов ЛР5 в PostgreSQL.")
    parser.add_argument("--host", default=os.getenv("PGHOST", "localhost"))
    parser.add_argument("--port", type=int, default=int(os.getenv("PGPORT", "5432")))
    parser.add_argument("--user", default=os.getenv("PGUSER", "postgres"))
    parser.add_argument("--dbname", default=os.getenv("PGDATABASE", "rental_db"))
    parser.add_argument("--query", type=int, choices=range(1, 6), help="Выполнить только указанный запрос")
    parser.add_argument("--sql", type=Path, default=Path(__file__).resolve().with_name("queries.sql"))
    parser.add_argument("--csv-dir", type=Path, help="Дополнительно сохранить каждый отчет в CSV (UTF-8, разделитель ;)")
    args = parser.parse_args()
    connection = None
    report = None
    report_path = Path(__file__).resolve().with_name("results.txt")

    def emit(message, *, file=None):
        print(message, file=file)
        if report is not None:
            print(message, file=report, flush=True)

    try:
        report = report_path.open("w", encoding="utf-8")
        queries = load_queries(args.sql)
        password = os.getenv("PGPASSWORD")
        if password is None:
            password = getpass.getpass(f"Пароль PostgreSQL для {args.user}: ")
        connection = psycopg2.connect(
            host=args.host, port=args.port, user=args.user,
            password=password, dbname=args.dbname, connect_timeout=10,
        )
        connection.set_session(readonly=True, isolation_level="REPEATABLE READ")
        with connection.cursor() as cursor:
            cursor.execute("SET TIME ZONE 'Europe/Moscow'")
            cursor.execute("SELECT CURRENT_DATE")
            report_date = cursor.fetchone()[0]
            emit(f"База: {args.dbname}. Отчетная дата: {report_date:%d.%m.%Y}")
            if args.csv_dir:
                args.csv_dir.mkdir(parents=True, exist_ok=True)
            for number, title, sql in queries:
                if args.query is not None and number != args.query:
                    continue
                emit(f"\nЗапрос {number}. {title}")
                cursor.execute(sql)
                headers = [column[0] for column in cursor.description]
                rows = cursor.fetchall()
                print_table(headers, rows, emit)
                if args.csv_dir:
                    path = args.csv_dir / f"query_{number}_{report_date.isoformat()}.csv"
                    with path.open("w", encoding="utf-8-sig", newline="") as output:
                        writer = csv.writer(output, delimiter=";")
                        writer.writerow(headers)
                        writer.writerows(rows)
                    emit(f"CSV: {path.resolve()}")
        return 0
    except (psycopg2.Error, OSError, ValueError, EOFError) as error:
        emit(f"Ошибка: {error}", file=sys.stderr)
        return 1
    finally:
        if connection is not None:
            connection.close()
        if report is not None:
            report.close()


if __name__ == "__main__":
    sys.exit(main())
