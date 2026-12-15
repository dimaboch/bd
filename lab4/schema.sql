\encoding UTF8
DROP TABLE IF EXISTS payment_document CASCADE;
DROP TABLE IF EXISTS rental_document CASCADE;
DROP TABLE IF EXISTS product_price_list_entry CASCADE;
DROP TABLE IF EXISTS product CASCADE;
DROP TABLE IF EXISTS price_list CASCADE;
DROP TABLE IF EXISTS employee CASCADE;
DROP TABLE IF EXISTS renter CASCADE;
DROP TABLE IF EXISTS manufacturer CASCADE;
DROP TABLE IF EXISTS position CASCADE;
DROP TABLE IF EXISTS individual CASCADE;
DROP TABLE IF EXISTS legal_entity CASCADE;

CREATE TABLE legal_entity (
    license VARCHAR(50) PRIMARY KEY,
    inn VARCHAR(10) CONSTRAINT legal_entity_inn_unique UNIQUE,
    company_name VARCHAR(200) NOT NULL,
    phone VARCHAR(20),
    corr_account VARCHAR(20),
    bank_name VARCHAR(100),
    bik VARCHAR(9),
    company_category VARCHAR(50),
    legal_address VARCHAR(200)
);

CREATE TABLE individual (
    passport_series_number CHAR(11) PRIMARY KEY,
    first_name VARCHAR(50) NOT NULL,
    last_name VARCHAR(50) NOT NULL,
    middle_name VARCHAR(50),
    address VARCHAR(200),
    birth_year INTEGER,
    gender VARCHAR(10) NOT NULL CHECK (gender IN ('мужской', 'женский')),
    phone VARCHAR(20)
);

CREATE TABLE position (
    position_id SERIAL PRIMARY KEY,
    name VARCHAR(100) NOT NULL
);

CREATE TABLE manufacturer (
    company_name VARCHAR(100) PRIMARY KEY,
    certificate_number VARCHAR(50)
);

CREATE TABLE renter (
    renter_id SERIAL PRIMARY KEY,
    passport_data CHAR(11) CONSTRAINT renter_passport_unique UNIQUE,
    license VARCHAR(50) CONSTRAINT renter_license_unique UNIQUE,
    assigned_version_id INTEGER NOT NULL,
    CONSTRAINT chk_renter_category CHECK ((passport_data IS NOT NULL) <> (license IS NOT NULL)),
    CONSTRAINT fk_renter_individual FOREIGN KEY (passport_data)
        REFERENCES individual(passport_series_number)
        ON DELETE RESTRICT ON UPDATE CASCADE,
    CONSTRAINT fk_renter_legal_entity FOREIGN KEY (license)
        REFERENCES legal_entity(license)
        ON DELETE RESTRICT ON UPDATE CASCADE
);

CREATE TABLE employee (
    passport_series_number CHAR(11) PRIMARY KEY,
    position_id INTEGER,
    login VARCHAR(50) UNIQUE,
    password VARCHAR(100),
    phone VARCHAR(20),
    otv_number_series VARCHAR(20),
    CONSTRAINT fk_employee_individual FOREIGN KEY (passport_series_number)
        REFERENCES individual(passport_series_number)
        ON DELETE RESTRICT ON UPDATE CASCADE,
    CONSTRAINT fk_employee_position FOREIGN KEY (position_id)
        REFERENCES position(position_id)
        ON DELETE RESTRICT ON UPDATE CASCADE
);

CREATE TABLE price_list (
    version_id SERIAL PRIMARY KEY,
    date DATE NOT NULL,
    otv_passport_number CHAR(11),
    previous_version_id INTEGER,
    name VARCHAR(100),
    CONSTRAINT fk_price_list_prev_version FOREIGN KEY (previous_version_id)
        REFERENCES price_list(version_id)
        ON DELETE SET NULL ON UPDATE CASCADE,
    CONSTRAINT fk_price_list_employee FOREIGN KEY (otv_passport_number)
        REFERENCES employee(passport_series_number)
        ON DELETE RESTRICT ON UPDATE CASCADE
);

CREATE TABLE product (
    article INTEGER PRIMARY KEY,
    name VARCHAR(200) NOT NULL,
    packaging VARCHAR(50),
    series_number_unit CHAR(11),
    company_name VARCHAR(100),
    quantity INTEGER NOT NULL CHECK (quantity >= 0), -- текущий остаток на складе
    CONSTRAINT fk_product_manufacturer FOREIGN KEY (company_name)
        REFERENCES manufacturer(company_name)
        ON DELETE SET NULL ON UPDATE CASCADE
);

CREATE TABLE product_price_list_entry (
    version_id INTEGER,
    article INTEGER,
    price NUMERIC(10, 2),
    CONSTRAINT pk_product_price_list_entry PRIMARY KEY (version_id, article),
    CONSTRAINT fk_ppl_entry_price_list FOREIGN KEY (version_id)
        REFERENCES price_list(version_id)
        ON DELETE CASCADE ON UPDATE CASCADE,
    CONSTRAINT fk_ppl_entry_product FOREIGN KEY (article)
        REFERENCES product(article)
        ON DELETE CASCADE ON UPDATE CASCADE
);

CREATE TABLE rental_document (
    contract_id SERIAL PRIMARY KEY,
    version_id INTEGER,
    article INTEGER,
    renter_id INTEGER,
    registration_date DATE,
    payment_date DATE,
    issue_date DATE,
    rental_period INTEGER,
    return_date DATE,
    manager_passport CHAR(11) NOT NULL REFERENCES employee(passport_series_number),
    registered_at TIMESTAMP NOT NULL,
    contract_amount NUMERIC(12, 2) NOT NULL CHECK (contract_amount >= 0),
    fine_amount NUMERIC(12, 2) NOT NULL DEFAULT 0 CHECK (fine_amount >= 0),
    CONSTRAINT chk_registration_time CHECK (registered_at::date = registration_date),
    CONSTRAINT chk_rental_period CHECK (rental_period > 0),
    CONSTRAINT chk_issue_date CHECK (issue_date >= registration_date),
    CONSTRAINT chk_return_date CHECK (return_date >= issue_date),
    CONSTRAINT fk_rental_price_entry FOREIGN KEY (version_id, article)
        REFERENCES product_price_list_entry(version_id, article),
    CONSTRAINT fk_rental_document_renter FOREIGN KEY (renter_id)
        REFERENCES renter(renter_id)
        ON DELETE RESTRICT ON UPDATE CASCADE,
    CONSTRAINT fk_rental_document_price_list FOREIGN KEY (version_id)
        REFERENCES price_list(version_id)
        ON DELETE RESTRICT ON UPDATE CASCADE,
    CONSTRAINT fk_rental_document_product FOREIGN KEY (article)
        REFERENCES product(article)
        ON DELETE RESTRICT ON UPDATE CASCADE
);

CREATE TABLE payment_document (
    payment_id SERIAL PRIMARY KEY,
    contract_id INTEGER NOT NULL,
    document_type VARCHAR(50),
    passport_series_number CHAR(11),
    datetime TIMESTAMP NOT NULL,
    amount NUMERIC(10, 2) NOT NULL,
    CONSTRAINT fk_payment_document_rental_document FOREIGN KEY (contract_id)
        REFERENCES rental_document(contract_id)
        ON DELETE CASCADE ON UPDATE CASCADE,
    CONSTRAINT fk_payment_document_employee FOREIGN KEY (passport_series_number)
        REFERENCES employee(passport_series_number)
        ON DELETE RESTRICT ON UPDATE CASCADE,
    CONSTRAINT chk_payment_amount_positive CHECK (amount >= 0)
);

-- Прайс создается после арендатора, поэтому внешний ключ добавляется здесь.
ALTER TABLE renter ADD CONSTRAINT fk_renter_assigned_price_list
    FOREIGN KEY (assigned_version_id) REFERENCES price_list(version_id)
    ON DELETE RESTRICT ON UPDATE CASCADE;
