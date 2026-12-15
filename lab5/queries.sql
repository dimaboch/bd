-- QUERY 1: Состояние дел всех арендаторов на конец текущей даты.
WITH payments AS (
    SELECT pd.contract_id, SUM(pd.amount) AS paid
    FROM payment_document pd
    WHERE pd.datetime < CURRENT_DATE + 1
    GROUP BY pd.contract_id
), contracts AS (
    SELECT d.renter_id, COUNT(*) AS documents,
           SUM(d.contract_amount) AS cost,
           COUNT(*) FILTER (WHERE d.contract_amount IS NULL) AS unknown_cost,
           SUM(COALESCE(p.paid, 0)) AS paid,
           COUNT(*) FILTER (WHERE d.issue_date <= CURRENT_DATE
             AND COALESCE(LEAST(d.return_date, CURRENT_DATE), CURRENT_DATE)
                 > d.issue_date + d.rental_period) AS overdue,
           SUM(d.fine_amount) AS fines,
           COUNT(*) FILTER (WHERE d.fine_amount IS NULL) AS unknown_fine,
           COUNT(*) FILTER (WHERE d.issue_date <= CURRENT_DATE
             AND (d.return_date IS NULL OR d.return_date > CURRENT_DATE)) AS outstanding
    FROM rental_document d LEFT JOIN payments p USING (contract_id)
    WHERE d.registration_date <= CURRENT_DATE
    GROUP BY d.renter_id
)
SELECT CASE WHEN r.passport_data IS NOT NULL THEN 'Физическое лицо'
            WHEN r.license IS NOT NULL THEN 'Юридическое лицо' ELSE 'Не указана' END AS "Категория",
       COALESCE(NULLIF(concat_ws(' ', i.last_name, i.first_name, i.middle_name), ''), l.company_name) AS "Арендатор",
       COALESCE(i.address, l.legal_address) AS "Адрес",
       COALESCE(i.phone, l.phone) AS "Телефон",
       COALESCE(c.documents, 0) AS "Документов",
       CASE WHEN c.unknown_cost > 0 THEN NULL ELSE COALESCE(c.cost, 0) END AS "Стоимость аренд",
       COALESCE(c.paid, 0) AS "Выплаты",
       COALESCE(c.overdue, 0) AS "Просрочено",
       CASE WHEN c.unknown_fine > 0 THEN NULL ELSE COALESCE(c.fines, 0) END AS "Штрафы",
       COALESCE(c.outstanding, 0) AS "Не возвращено"
FROM renter r LEFT JOIN individual i ON i.passport_series_number = r.passport_data
LEFT JOIN legal_entity l ON l.license = r.license
LEFT JOIN contracts c USING (renter_id)
ORDER BY r.renter_id;

-- QUERY 2: Статистика по товарам с наибольшим количеством дней аренды.
WITH product_totals AS (
    SELECT p.article, p.name, m.company_name, p.quantity,
           SUM(d.rental_period) AS total_days,
           ROUND(AVG(d.rental_period), 2) AS avg_days,
           COUNT(*) AS documents, COUNT(DISTINCT d.renter_id) AS clients,
           CASE WHEN COUNT(d.contract_amount) = COUNT(*) THEN SUM(d.contract_amount) END AS income,
           COUNT(*) FILTER (WHERE d.return_date IS NULL OR d.return_date > CURRENT_DATE) AS on_hands
    FROM product p
    JOIN rental_document d ON d.article = p.article
    LEFT JOIN manufacturer m ON m.company_name = p.company_name
    WHERE d.issue_date <= CURRENT_DATE AND d.rental_period > 0
    GROUP BY p.article, p.name, m.company_name, p.quantity
    HAVING SUM(d.rental_period) > 0
), ranked AS (
    SELECT *, DENSE_RANK() OVER (ORDER BY total_days DESC) AS place
    FROM product_totals
)
SELECT name AS "Товар", article AS "Артикул", company_name AS "Изготовитель",
       total_days AS "Всего дней", avg_days AS "Средний срок",
       documents AS "Документов", clients AS "Клиентов", income AS "Доход",
       quantity AS "На складе", on_hands AS "На руках"
FROM ranked WHERE place <= 3 ORDER BY article;

-- QUERY 3: Статистика по прайс-листам с наибольшим количеством документов.
WITH usage AS (
    SELECT version_id, COUNT(*) AS documents
    FROM rental_document WHERE registration_date <= CURRENT_DATE
    GROUP BY version_id
), never_ordered AS (
    SELECT r.renter_id FROM renter r
    LEFT JOIN rental_document d ON d.renter_id = r.renter_id
        AND d.registration_date <= CURRENT_DATE
    WHERE d.contract_id IS NULL
), assigned AS (
    SELECT r.assigned_version_id AS version_id, COUNT(*) AS clients,
           COUNT(*) FILTER (WHERE r.license IS NOT NULL) AS legal,
           COUNT(*) FILTER (WHERE r.passport_data IS NOT NULL) AS physical,
           COUNT(n.renter_id) AS no_orders,
           COUNT(*) FILTER (WHERE EXTRACT(YEAR FROM CURRENT_DATE) - i.birth_year > 30) AS over30
    FROM renter r LEFT JOIN never_ordered n USING (renter_id)
    LEFT JOIN individual i ON i.passport_series_number = r.passport_data
    GROUP BY r.assigned_version_id
), items AS (
    SELECT version_id, COUNT(*) AS products FROM product_price_list_entry GROUP BY version_id
), ranked AS (
    SELECT pl.*, COALESCE(u.documents, 0) AS documents,
           DENSE_RANK() OVER (ORDER BY COALESCE(u.documents, 0) DESC) AS place
    FROM price_list pl LEFT JOIN usage u USING (version_id)
)
SELECT pl.name AS "Прайс-лист", COALESCE(it.products, 0) AS "Товаров",
       pl.documents AS "Документов", COALESCE(a.clients, 0) AS "Арендаторов",
       COALESCE(a.legal, 0) AS "Юрлиц", COALESCE(a.physical, 0) AS "Физлиц",
       COALESCE(a.no_orders, 0) AS "Без заказов", COALESCE(a.over30, 0) AS "Старше 30"
FROM ranked pl LEFT JOIN assigned a USING (version_id) LEFT JOIN items it USING (version_id)
WHERE pl.place <= 3 AND pl.documents > 0 ORDER BY pl.version_id;

-- QUERY 4: Статистика по товарам за заданное число последних дней.
WITH params AS (
    SELECT 14 AS day_count, COALESCE(MAX(issue_date), CURRENT_DATE) AS report_date
    FROM rental_document
), days AS (
    SELECT params.report_date - g.k AS day
    FROM params CROSS JOIN LATERAL generate_series(0, params.day_count) AS g(k)
), counts AS (
    SELECT p.article, p.name, days.day, COUNT(d.contract_id) AS n
    FROM product p CROSS JOIN days
    LEFT JOIN rental_document d ON d.article = p.article AND d.issue_date = days.day
    GROUP BY p.article, p.name, days.day
), dynamics AS (
    SELECT *, LAG(n) OVER (PARTITION BY article ORDER BY day) AS prev
    FROM counts
)
SELECT article AS "Артикул", name AS "Товар", day AS "Дата",
       n AS "Документов",
       CASE WHEN prev = 0 THEN '-'
            ELSE ROUND(100.0 * (n - prev) / NULLIF(prev, 0), 2)::text
       END AS "Прирост, %"
FROM dynamics CROSS JOIN params
WHERE day > params.report_date - params.day_count
ORDER BY article, day;

-- QUERY 5: Статистика по менеджерам за предыдущий календарный месяц.
WITH bounds AS (
    SELECT (date_trunc('month', CURRENT_DATE) - INTERVAL '1 month')::date AS lo,
           date_trunc('month', CURRENT_DATE)::date AS hi
), month_docs AS (
    SELECT d.* FROM rental_document d CROSS JOIN bounds b
    WHERE d.registration_date >= b.lo AND d.registration_date < b.hi
), totals AS (
    SELECT manager_passport, COUNT(*) AS documents,
           CASE WHEN COUNT(contract_amount) = COUNT(*) THEN SUM(contract_amount) END AS revenue,
           CASE WHEN COUNT(contract_amount) = COUNT(*) THEN ROUND(AVG(contract_amount), 2) END AS avg_cost,
           COUNT(DISTINCT article) AS products
    FROM month_docs GROUP BY manager_passport
), product_rank AS (
    SELECT manager_passport, article, COUNT(*) AS n,
           ROW_NUMBER() OVER (PARTITION BY manager_passport ORDER BY COUNT(*) DESC, article) AS rn
    FROM month_docs WHERE article IS NOT NULL GROUP BY manager_passport, article
), price_rank AS (
    SELECT manager_passport, version_id,
           ROW_NUMBER() OVER (PARTITION BY manager_passport ORDER BY COUNT(*) DESC, version_id) AS rn
    FROM month_docs WHERE version_id IS NOT NULL GROUP BY manager_passport, version_id
), slots AS (
    SELECT manager_passport,
           CASE WHEN registered_at::time >= TIME '09:00' AND registered_at::time < TIME '12:00' THEN 1
                WHEN registered_at::time >= TIME '12:00' AND registered_at::time < TIME '16:00' THEN 2
                WHEN registered_at::time >= TIME '16:00' AND registered_at::time < TIME '20:00' THEN 3 END AS slot
    FROM month_docs
), time_rank AS (
    SELECT manager_passport, slot,
           ROW_NUMBER() OVER (PARTITION BY manager_passport ORDER BY COUNT(*) DESC, slot) AS rn
    FROM slots WHERE slot IS NOT NULL GROUP BY manager_passport, slot
)
SELECT concat_ws(' ', i.last_name, i.first_name, i.middle_name) AS "Менеджер",
       COALESCE(e.phone, i.phone) AS "Телефон", i.gender AS "Пол",
       COALESCE(t.documents, 0) AS "Документов",
       CASE WHEN t.documents IS NULL THEN 0 ELSE t.revenue END AS "Выручка",
       t.avg_cost AS "Средняя стоимость", COALESCE(t.products, 0) AS "Разных товаров",
       p.name AS "Популярный товар", COALESCE(pr.n, 0) AS "Договоров с товаром",
       pl.name AS "Популярный прайс",
       CASE tr.slot WHEN 1 THEN 'утром' WHEN 2 THEN 'днем' WHEN 3 THEN 'вечером' END AS "Время"
FROM employee e JOIN individual i USING (passport_series_number)
JOIN position pos USING (position_id)
LEFT JOIN totals t ON t.manager_passport = e.passport_series_number
LEFT JOIN product_rank pr ON pr.manager_passport = e.passport_series_number AND pr.rn = 1
LEFT JOIN product p ON p.article = pr.article
LEFT JOIN price_rank lr ON lr.manager_passport = e.passport_series_number AND lr.rn = 1
LEFT JOIN price_list pl ON pl.version_id = lr.version_id
LEFT JOIN time_rank tr ON tr.manager_passport = e.passport_series_number AND tr.rn = 1
WHERE pos.name IN ('Manager', 'Senior Manager', 'Менеджер', 'Старший менеджер')
ORDER BY e.passport_series_number;
