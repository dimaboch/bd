-- Успешный сценарий выполняй от BEGIN до ROLLBACK.
-- Для проверки ошибки выдели SQL внутри /* ... */ без самих знаков комментария.
-- Если сценарий ошибки начинает транзакцию, после ошибки отдельно выполни ROLLBACK в той же вкладке.

-- Триггер 1. Проверка склада

-- Успешный сценарий. Оформление без даты выдачи, затем выдача.
BEGIN;

SELECT article, name, quantity FROM product WHERE article = 1;

INSERT INTO rental_document (
    version_id, article, renter_id, registration_date, rental_period,
    manager_passport, registered_at, contract_amount
)
SELECT version_id, article, renter_id, CURRENT_DATE, rental_period,
       manager_passport, LOCALTIMESTAMP, contract_amount
FROM rental_document
WHERE article = 1
ORDER BY contract_id
LIMIT 1
RETURNING contract_id, article, issue_date;

-- После оформления остаток прежний.
SELECT article, quantity FROM product WHERE article = 1;

UPDATE rental_document
SET issue_date = CURRENT_DATE
WHERE contract_id = currval(pg_get_serial_sequence('rental_document', 'contract_id'))
RETURNING contract_id, article, issue_date;

-- После выдачи остаток меньше на 1.
SELECT article, quantity FROM product WHERE article = 1;

ROLLBACK;

-- Ошибка. Оформление при остатке 0.
-- Ожидаем: Товара с артикулом 1 нет на складе.

BEGIN;

UPDATE product SET quantity = 0 WHERE article = 1;

INSERT INTO rental_document (article, manager_passport, registered_at, contract_amount)
SELECT article, manager_passport, LOCALTIMESTAMP, contract_amount
FROM rental_document
WHERE article = 1
ORDER BY contract_id
LIMIT 1;

ROLLBACK;


-- Триггер 2. Копирование прайса

-- Успешный сценарий. INSERT автоматически копирует позиции и цены.
BEGIN;

INSERT INTO price_list (date, name)
VALUES (CURRENT_DATE, 'ЛР6: копирование')
RETURNING version_id;

SELECT version_id, previous_version_id
FROM price_list
WHERE name = 'ЛР6: копирование';

SELECT new_item.article, old_item.price AS previous_price, new_item.price AS copied_price
FROM price_list AS new_list
JOIN product_price_list_entry AS new_item ON new_item.version_id = new_list.version_id
JOIN product_price_list_entry AS old_item
    ON old_item.version_id = new_list.previous_version_id AND old_item.article = new_item.article
WHERE new_list.name = 'ЛР6: копирование'
ORDER BY new_item.article
LIMIT 5;

ROLLBACK;

-- Ошибка. Указана самая старая версия вместо ближайшего предшественника.
-- Ожидаем: «Предыдущая версия прайса … должна быть …».

BEGIN;

INSERT INTO price_list (date, name, previous_version_id)
VALUES (CURRENT_DATE, 'ЛР6: неверный предшественник',
        (SELECT version_id FROM price_list ORDER BY date, version_id LIMIT 1));

ROLLBACK;

-- Процедура 1. Создание прайса

-- Успешный сценарий. Наценка, затем скидка на основе нового прайса.
BEGIN;

CALL create_price_list(10, 'ЛР6: наценка');
CALL create_price_list(-10, 'ЛР6: скидка');

SELECT new_list.name, new_list.version_id, new_list.previous_version_id,
       new_item.article, old_item.price AS previous_price, new_item.price AS new_price
FROM price_list AS new_list
JOIN product_price_list_entry AS new_item ON new_item.version_id = new_list.version_id
JOIN product_price_list_entry AS old_item
    ON old_item.version_id = new_list.previous_version_id AND old_item.article = new_item.article
WHERE new_list.name IN ('ЛР6: наценка', 'ЛР6: скидка')
  AND new_item.article IN (1, 2)
ORDER BY new_list.version_id, new_item.article;

ROLLBACK;

-- Ошибка. Скидка больше 100%.
-- Ожидаем: «Укажите конечный процент не меньше -100».

CALL create_price_list(-101, 'ЛР6: неверная скидка');
-- Процедура 2. Регистрация клиента

-- Успешный сценарий. Физлицо. Два CALL должны вернуть одинаковый ID.
BEGIN;

CALL register_client('individual', p_passport => '9999 999998',
    p_first_name => 'Анна', p_last_name => 'Орлова', p_gender => 'женский');

CALL register_client('individual', p_passport => '9999 999998',
    p_first_name => 'Анна', p_last_name => 'Соколова', p_gender => 'женский');

SELECT r.renter_id, i.first_name, i.last_name, r.assigned_version_id
FROM renter AS r
JOIN individual AS i ON i.passport_series_number = r.passport_data
WHERE i.passport_series_number = '9999 999998';

ROLLBACK;

-- Успешный сценарий. Юрлицо. Тот же ИНН сохраняет ID и обновляет название.
BEGIN;

CALL register_client('legal', p_inn => '9999999998',
    p_license => 'LAB6-SQLTOOLS', p_company_name => 'Тестовая компания');

CALL register_client('legal', p_inn => '9999999998',
    p_license => 'LAB6-SQLTOOLS', p_company_name => 'Новое название');

SELECT r.renter_id, l.inn, l.company_name, r.assigned_version_id
FROM renter AS r
JOIN legal_entity AS l USING (license)
WHERE l.inn = '9999999998';

ROLLBACK;

-- Ошибка. Юрлицо с ИНН неверной длины.
-- Ожидаем: «Укажите ИНН из 10 цифр, лицензию и название организации».

CALL register_client('legal', p_inn => '123',
    p_license => 'LAB6-SQLTOOLS', p_company_name => 'Тестовая компания');
