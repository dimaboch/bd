import argparse
import getpass
import os
import random
import sys
from datetime import date, datetime, timedelta
from decimal import Decimal

import psycopg2
from faker import Faker

fake = Faker()


def make_passport() -> str:
    return f"{random.randint(1000, 9999)} {random.randint(100000, 999999)}"


def make_phone() -> str:
    return f"+1-{random.randint(200, 999)}-{random.randint(100, 999)}-{random.randint(1000, 9999)}"


def make_corr_account() -> str:
    return "".join(random.choices("0123456789", k=20))


def make_bik() -> str:
    return "".join(random.choices("0123456789", k=9))


def build_rental_plan(today, products):
    """Аренды за последние 15 дней, прошлый месяц и более ранние даты."""
    # Последний товар остается без аренд для отчета по дневной динамике.
    rentable_products = products[:-1]
    demand_weights = [random.uniform(0.3, 3.0) for _ in rentable_products]
    plan = []
    for offset in range(14, -1, -1):
        day = today - timedelta(days=offset)
        articles = random.choices(rentable_products, demand_weights, k=random.randint(75, 145))
        plan.extend((day, article) for article in articles)

    month_end = today.replace(day=1) - timedelta(days=1)
    month_start = month_end.replace(day=1)
    for article in random.choices(rentable_products, demand_weights, k=180):
        plan.append((month_start + timedelta(days=random.randrange(month_end.day)), article))
    for article in random.choices(rentable_products, demand_weights, k=120):
        plan.append((month_start - timedelta(days=random.randint(1, 120)), article))
    return plan


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--as-of', type=date.fromisoformat, default=date.today(),
                        help='Дата контрольного набора YYYY-MM-DD (по умолчанию сегодня)')
    parser.add_argument('--seed', type=int,
                        help='Начальное число для воспроизводимой генерации')
    parser.add_argument(
        "--dsn",
        default=os.getenv("DATABASE_URL"),
    )
    parser.add_argument('--host', default=os.getenv('PGHOST', 'localhost'))
    parser.add_argument('--port', default=os.getenv('PGPORT', '5432'))
    parser.add_argument('--user', default=os.getenv('PGUSER', 'postgres'))
    parser.add_argument('--dbname', default=os.getenv('PGDATABASE', 'rental_db'))
    args = parser.parse_args()
    today = args.as_of
    if args.seed is not None:
        random.seed(args.seed)
        fake.seed_instance(args.seed)

    print("Connecting to database...")
    try:
        if args.dsn:
            conn = psycopg2.connect(args.dsn)
        else:
            password = os.getenv('PGPASSWORD')
            if password is None:
                password = getpass.getpass(f'Пароль PostgreSQL для {args.user}: ')
            conn = psycopg2.connect(
                host=args.host, port=args.port, user=args.user,
                dbname=args.dbname, password=password, connect_timeout=10,
            )
    except UnicodeDecodeError:
        print('Не удалось подключиться к PostgreSQL: сообщение сервера не удалось '
              'декодировать. Проверьте пароль, пользователя, имя базы и порт.')
        sys.exit(1)
    except Exception as e:
        print(f"Connection failed: {e}")
        sys.exit(1)

    conn.autocommit = False
    cur = conn.cursor()

    try:
        # Генератор рассчитан на однократную загрузку после schema.sql и seed.sql.
        for table in ('legal_entity', 'individual', 'renter', 'employee', 'price_list',
                      'product', 'product_price_list_entry', 'rental_document', 'payment_document'):
            cur.execute(f'SELECT EXISTS (SELECT 1 FROM {table})')
            if cur.fetchone()[0]:
                raise ValueError(
                    'База уже содержит данные. Повторная генерация отменена. '
                    'Для отчетов запустите lab5/run_queries.py.'
                )
        print("Inserting legal entities...")
        legal_entities = []
        for i in range(15):
            license = f"LIC-{i:04d}-{random.randint(1000, 9999)}"
            inn = f"770000{i + 1:04d}"
            legal_entities.append(license)
            cur.execute(
                """INSERT INTO legal_entity
                   (license, inn, company_name, phone, corr_account, bank_name,
                    bik, company_category, legal_address)
                   VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s)""",
                (
                    license,
                    inn,
                    fake.company(),
                    make_phone(),
                    make_corr_account(),
                    "Bank of America",
                    make_bik(),
                    random.choice(["LLC", "JSC", "PJSC", "Sole Proprietor"]),
                    fake.address().replace("\n", ", "),
                ),
            )

        print("Inserting individuals...")
        individuals = []
        for _ in range(120):
            passport = make_passport()
            while passport in individuals:
                passport = make_passport()
            individuals.append(passport)
            gender = random.choice(['мужской', 'женский'])
            first_name = fake.first_name_male if gender == 'мужской' else fake.first_name_female
            last_name = fake.last_name_male if gender == 'мужской' else fake.last_name_female
            cur.execute(
                """INSERT INTO individual
                   (passport_series_number, first_name, last_name,
                    middle_name, address, birth_year, phone, gender)
                   VALUES (%s, %s, %s, %s, %s, %s, %s, %s)""",
                (
                    passport,
                    first_name(),
                    last_name(),
                    None,
                    fake.address().replace("\n", ", "),
                    random.randint(today.year - 65, today.year - 18),
                    make_phone(),
                    gender,
                ),
            )

        print("Fetching positions...")
        cur.execute("SELECT position_id FROM position ORDER BY position_id")
        positions_ids = [row[0] for row in cur.fetchall()]
        cur.execute("SELECT position_id FROM position WHERE name IN ('Manager', 'Senior Manager') ORDER BY position_id")
        manager_positions = [row[0] for row in cur.fetchall()]
        if not manager_positions:
            raise ValueError('Сначала загрузите seed.sql: отсутствуют должности менеджеров')

        print("Inserting employees...")
        employee_passports = random.sample(individuals, k=15)
        manager_passports = []
        for i, passport in enumerate(employee_passports):
            position_id = manager_positions[i % len(manager_positions)] if i < 4 else random.choice(positions_ids)
            if position_id in manager_positions:
                manager_passports.append(passport)
            cur.execute(
                """INSERT INTO employee
                   (passport_series_number, position_id, login, password,
                    phone, otv_number_series)
                   VALUES (%s, %s, %s, %s, %s, %s)""",
                (
                    passport,
                    position_id,
                    f"user_{i:03d}",
                    f"pass_{random.randint(1000, 9999)}",
                    make_phone(),
                    f"OTV-{random.randint(100, 999)}",
                ),
            )

        print("Inserting price lists...")
        price_list_ids = []
        prev = None
        for version in range(3):
            cur.execute(
                """INSERT INTO price_list
                   (date, otv_passport_number, previous_version_id, name)
                   VALUES (%s, %s, %s, %s) RETURNING version_id""",
                (
                    today - timedelta(days=400 - version * 10),
                    random.choice(employee_passports),
                    prev,
                    f"Price list v{version + 1}",
                ),
            )
            price_list_ids.append(cur.fetchone()[0])
            prev = price_list_ids[-1]

        print("Inserting renters...")
        free_individuals = [p for p in individuals if p not in employee_passports]
        renter_ids = []
        assigned_prices = {}
        for passport, license_ in (
            [(p, None) for p in random.sample(free_individuals, k=10)]
            + [(None, lic) for lic in random.sample(legal_entities, k=10)]
        ):
            price_id = price_list_ids[len(renter_ids) % len(price_list_ids)]
            cur.execute(
                """INSERT INTO renter (passport_data, license, assigned_version_id)
                   VALUES (%s, %s, %s) RETURNING renter_id""",
                (passport, license_, price_id),
            )
            renter_id = cur.fetchone()[0]
            renter_ids.append(renter_id)
            assigned_prices[renter_id] = price_id
        # По одному физлицу и юрлицу на каждом прайсе оставляем без заказов.
        inactive = set(renter_ids[:3] + renter_ids[10:13])
        active_renters = [r for r in renter_ids if r not in inactive]

        print("Fetching manufacturers...")
        cur.execute("SELECT company_name FROM manufacturer ORDER BY company_name")
        manufacturers = [row[0] for row in cur.fetchall()]

        print("Inserting products...")
        products = []
        for i in range(60):
            article = i + 1
            products.append(article)
            cur.execute(
                """INSERT INTO product
                   (article, name, packaging, series_number_unit,
                    company_name, quantity)
                   VALUES (%s, %s, %s, %s, %s, %s)""",
                (
                    article,
                    f"{fake.word().capitalize()} {random.choice(['Drill', 'Screwdriver', 'Perforator', 'Saw', 'Sander'])}",
                    random.choice(["Case", "Box", "Pallet", "Blister"]),
                    f"{random.randint(1000, 9999)} {random.randint(100000, 999999)}",
                    random.choice(manufacturers),
                    random.randint(1, 200),
                ),
            )

        print("Inserting product price list entries...")
        prices = {}
        price_products = {}
        for version_id in price_list_ids:
            # Общий ассортимент позволяет показать ежедневный спрос на каждый товар.
            price_products[version_id] = products[:-1]
            for article in price_products[version_id]:
                price = Decimal(random.randint(50000, 5000000)) / 100
                cur.execute(
                    """INSERT INTO product_price_list_entry
                       (version_id, article, price) VALUES (%s, %s, %s)""",
                    (version_id, article, price),
                )
                prices[version_id, article] = price

        print("Inserting rental documents...")
        rentals = []
        rental_plan = build_rental_plan(today, products)
        # Оставляем одного менеджера без договоров для отчета с нулевой нагрузкой.
        active_managers = manager_passports[:-1]
        renter_weights = [random.uniform(0.5, 3.0) for _ in active_renters]
        manager_weights = [random.uniform(0.5, 3.0) for _ in active_managers]
        selected_renters = random.choices(active_renters, renter_weights, k=len(rental_plan))
        selected_managers = random.choices(active_managers, manager_weights, k=len(rental_plan))
        assignments = zip(rental_plan, selected_renters, selected_managers)
        for (reg_date, article), renter_id, manager in assignments:
            rental_days = random.randint(1, 30)
            version_id = assigned_prices[renter_id]
            registered_at = datetime.combine(reg_date, datetime.min.time()).replace(
                hour=random.randrange(9, 20), minute=random.randrange(60))
            due_date = reg_date + timedelta(days=rental_days)
            delay = random.randint(1, 7) if random.random() < 0.25 else 0
            returned = due_date + timedelta(days=delay)
            return_date = returned if returned <= today and random.random() < 0.8 else None
            overdue_days = max(0, ((return_date or today) - due_date).days)
            # Учебный тариф: цена за сутки; штраф — 10% суточной цены за день просрочки.
            amount = prices[version_id, article] * rental_days
            fine = (prices[version_id, article] * Decimal('0.10') * overdue_days).quantize(Decimal('0.01'))
            cur.execute(
                """INSERT INTO rental_document
                   (version_id, article, renter_id,
                    registration_date, payment_date, issue_date,
                    rental_period, return_date, manager_passport, registered_at,
                    contract_amount, fine_amount)
                   VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)
                   RETURNING contract_id""",
                (
                    version_id,
                    article,
                    renter_id,
                    reg_date,
                    None,
                    reg_date,
                    rental_days,
                    return_date, manager, registered_at, amount, fine,
                ),
            )
            rentals.append((cur.fetchone()[0], registered_at, amount))

        print("Inserting payment documents...")
        for contract_id, registered_at, amount in rentals:
            num_payments = random.randrange(4)
            last_payment = None
            # Оплаты не предшествуют договору и не выходят за отчетную дату.
            paid_percent = random.randint(20, 80) if random.random() < 1 / 3 else 100
            total_cents = int(amount * 100) * paid_percent // 100
            for part in range(num_payments):
                pay_dt = registered_at + timedelta(minutes=part + 1)
                cents = total_cents // num_payments + (1 if part < total_cents % num_payments else 0)
                cur.execute(
                    """INSERT INTO payment_document
                       (contract_id, document_type, passport_series_number,
                        datetime, amount)
                       VALUES (%s, %s, %s, %s, %s)""",
                    (
                        contract_id,
                        random.choice(["Cash", "Card", "Transfer"]),
                        random.choice(employee_passports),
                        pay_dt,
                        Decimal(cents) / 100,
                    ),
                )
                if last_payment is None or pay_dt > last_payment:
                    last_payment = pay_dt

            # payment_date — только если была хоть одна оплата
            if last_payment is not None:
                cur.execute(
                    "UPDATE rental_document SET payment_date = %s "
                    "WHERE contract_id = %s",
                    (last_payment.date(), contract_id),
                )

        conn.commit()
        print(f"SUCCESS: Data generated successfully. Rental documents: {len(rentals)}")

    except Exception as e:
        conn.rollback()
        print(f"ERROR: {e}")
        sys.exit(1)
    finally:
        cur.close()
        conn.close()


if __name__ == "__main__":
    main()
