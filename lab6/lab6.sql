BEGIN;

-- Триггер 1. Проверяет наличие товара при оформлении и списывает единицу при выдаче.
CREATE OR REPLACE FUNCTION check_rental_stock()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    IF TG_OP = 'UPDATE' THEN
        IF OLD.issue_date IS NOT NULL THEN
            IF NEW.issue_date IS NULL OR NEW.article IS DISTINCT FROM OLD.article THEN
                RAISE EXCEPTION 'Нельзя отменить выдачу или заменить артикул выданного товара';
            END IF;
            RETURN NULL;
        END IF;
        IF NEW.issue_date IS NULL AND NEW.article IS NOT DISTINCT FROM OLD.article THEN
            RETURN NULL;
        END IF;
    END IF;

    IF NEW.article IS NULL THEN
        RAISE EXCEPTION 'В документе аренды необходимо указать артикул';
    END IF;

    IF NEW.issue_date IS NULL THEN
        PERFORM 1 FROM product WHERE article = NEW.article AND quantity > 0;
    ELSE
        UPDATE product
        SET quantity = quantity - 1
        WHERE article = NEW.article AND quantity > 0;
    END IF;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Товара с артикулом % нет на складе', NEW.article;
    END IF;
    RETURN NULL;
END;
$$;

-- Подключаем проверку к добавлению договора и изменению артикула или даты выдачи.
DROP TRIGGER IF EXISTS rental_stock ON rental_document;
CREATE TRIGGER rental_stock
AFTER INSERT OR UPDATE OF article, issue_date ON rental_document
FOR EACH ROW EXECUTE FUNCTION check_rental_stock();

-- Триггер 2. Копирует товары и цены из предыдущего прайс-листа.
CREATE OR REPLACE FUNCTION copy_previous_price_entries()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    new_price RECORD;
    previous_id INTEGER;
BEGIN
    FOR new_price IN SELECT * FROM inserted_prices ORDER BY date, version_id
    LOOP
        SELECT version_id INTO previous_id
        FROM price_list
        WHERE (date, version_id) < (new_price.date, new_price.version_id)
        ORDER BY date DESC, version_id DESC
        LIMIT 1;

        IF new_price.previous_version_id IS NOT NULL
           AND new_price.previous_version_id IS DISTINCT FROM previous_id THEN
            RAISE EXCEPTION 'Предыдущая версия прайса % должна быть %',
                new_price.version_id, previous_id;
        END IF;

        UPDATE price_list
        SET previous_version_id = previous_id
        WHERE version_id = new_price.version_id
          AND previous_version_id IS DISTINCT FROM previous_id;

        INSERT INTO product_price_list_entry (version_id, article, price)
        SELECT new_price.version_id, article, price
        FROM product_price_list_entry
        WHERE version_id = previous_id;
    END LOOP;
    RETURN NULL;
END;
$$;

-- Подключаем копирование к вставке одной или нескольких версий прайса.
DROP TRIGGER IF EXISTS price_list_copy_entries ON price_list;
CREATE TRIGGER price_list_copy_entries
AFTER INSERT ON price_list
REFERENCING NEW TABLE AS inserted_prices
FOR EACH STATEMENT EXECUTE FUNCTION copy_previous_price_entries();

-- Процедура 1. Создаёт прайс на текущую дату, меняет цены на заданный процент и округляет до десятков рублей.
CREATE OR REPLACE PROCEDURE create_price_list(
    IN p_percent NUMERIC,
    IN p_name VARCHAR,
    INOUT p_version_id INTEGER DEFAULT NULL
)
LANGUAGE plpgsql
AS $$
DECLARE
    source_price price_list%ROWTYPE;
BEGIN
    IF p_percent IS NULL OR p_percent < -100
       OR p_percent IN ('NaN'::numeric, 'Infinity'::numeric) THEN
        RAISE EXCEPTION 'Укажите конечный процент не меньше -100';
    END IF;
    IF p_name IS NULL OR btrim(p_name) = '' THEN
        RAISE EXCEPTION 'Укажите название нового прайса';
    END IF;

    LOCK TABLE price_list IN SHARE ROW EXCLUSIVE MODE;
    SELECT * INTO source_price
    FROM price_list
    ORDER BY date DESC, version_id DESC
    LIMIT 1;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Сначала создайте исходный прайс';
    END IF;
    IF source_price.date > CURRENT_DATE THEN
        RAISE EXCEPTION 'Дата исходного прайса позже текущей даты';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM product_price_list_entry WHERE version_id = source_price.version_id
    ) THEN
        RAISE EXCEPTION 'В исходном прайсе нет товаров';
    END IF;

    INSERT INTO price_list (date, otv_passport_number, previous_version_id, name)
    VALUES (CURRENT_DATE, source_price.otv_passport_number, source_price.version_id, p_name)
    RETURNING version_id INTO p_version_id;

    UPDATE product_price_list_entry
    SET price = ROUND(price * (1 + p_percent / 100) / 10) * 10
    WHERE version_id = p_version_id;
END;
$$;

-- Процедура 2. Регистрирует или обновляет клиента по паспорту или ИНН и возвращает его ID.
CREATE OR REPLACE PROCEDURE register_client(
    IN p_client_type TEXT,
    IN p_price_id INTEGER DEFAULT NULL,
    IN p_passport TEXT DEFAULT NULL,
    IN p_first_name TEXT DEFAULT NULL,
    IN p_last_name TEXT DEFAULT NULL,
    IN p_gender TEXT DEFAULT NULL,
    IN p_middle_name TEXT DEFAULT NULL,
    IN p_birth_year INTEGER DEFAULT NULL,
    IN p_inn TEXT DEFAULT NULL,
    IN p_license TEXT DEFAULT NULL,
    IN p_company_name TEXT DEFAULT NULL,
    IN p_corr_account TEXT DEFAULT NULL,
    IN p_bank_name TEXT DEFAULT NULL,
    IN p_bik TEXT DEFAULT NULL,
    IN p_company_category TEXT DEFAULT NULL,
    IN p_phone TEXT DEFAULT NULL,
    IN p_address TEXT DEFAULT NULL,
    INOUT p_client_id INTEGER DEFAULT NULL
)
LANGUAGE plpgsql
AS $$
DECLARE
    price_id INTEGER;
    client_license VARCHAR(50);
BEGIN
    IF p_client_type IS NULL OR p_client_type NOT IN ('individual', 'legal') THEN
        RAISE EXCEPTION 'Тип клиента должен быть individual или legal';
    END IF;

    price_id := p_price_id;
    IF price_id IS NULL THEN
        SELECT version_id INTO price_id
        FROM price_list
        WHERE date <= CURRENT_DATE
        ORDER BY date DESC, version_id DESC
        LIMIT 1;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM price_list WHERE version_id = price_id) THEN
        RAISE EXCEPTION 'Для регистрации нужен существующий прайс';
    END IF;

    IF p_client_type = 'individual' THEN
        IF p_passport IS NULL OR p_passport !~ '^[0-9]{4} [0-9]{6}$'
           OR NULLIF(btrim(p_first_name), '') IS NULL
           OR NULLIF(btrim(p_last_name), '') IS NULL
           OR p_gender IS NULL OR p_gender NOT IN ('мужской', 'женский') THEN
            RAISE EXCEPTION 'Укажите паспорт в формате 1234 567890, имя, фамилию и пол';
        END IF;

        INSERT INTO individual (
            passport_series_number, first_name, last_name, middle_name, address, birth_year, gender, phone
        )
        VALUES (p_passport, p_first_name, p_last_name, p_middle_name, p_address, p_birth_year, p_gender, p_phone)
        ON CONFLICT (passport_series_number) DO UPDATE
        SET first_name = EXCLUDED.first_name, last_name = EXCLUDED.last_name,
            middle_name = EXCLUDED.middle_name, address = EXCLUDED.address,
            birth_year = EXCLUDED.birth_year, gender = EXCLUDED.gender, phone = EXCLUDED.phone;

        INSERT INTO renter (passport_data, assigned_version_id)
        VALUES (p_passport, price_id)
        ON CONFLICT (passport_data) DO UPDATE
        SET assigned_version_id = COALESCE(p_price_id, renter.assigned_version_id)
        RETURNING renter_id INTO p_client_id;
    ELSE
        IF p_inn IS NULL OR p_inn !~ '^[0-9]{10}$'
           OR NULLIF(btrim(p_license), '') IS NULL
           OR NULLIF(btrim(p_company_name), '') IS NULL THEN
            RAISE EXCEPTION 'Укажите ИНН из 10 цифр, лицензию и название организации';
        END IF;

        INSERT INTO legal_entity (
            inn, license, company_name, phone, corr_account, bank_name, bik, company_category, legal_address
        )
        VALUES (p_inn, p_license, p_company_name, p_phone, p_corr_account,
                p_bank_name, p_bik, p_company_category, p_address)
        ON CONFLICT (inn) DO UPDATE
        SET license = EXCLUDED.license, company_name = EXCLUDED.company_name,
            phone = EXCLUDED.phone, corr_account = EXCLUDED.corr_account,
            bank_name = EXCLUDED.bank_name, bik = EXCLUDED.bik,
            company_category = EXCLUDED.company_category, legal_address = EXCLUDED.legal_address
        RETURNING license INTO client_license;

        INSERT INTO renter (license, assigned_version_id)
        VALUES (client_license, price_id)
        ON CONFLICT (license) DO UPDATE
        SET assigned_version_id = COALESCE(p_price_id, renter.assigned_version_id)
        RETURNING renter_id INTO p_client_id;
    END IF;
END;
$$;

COMMIT;
