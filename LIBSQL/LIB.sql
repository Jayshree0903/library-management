-- ===========================
-- Simple Library Management DB
-- MySQL 8+ Simplified Version
-- ===========================

DROP DATABASE IF EXISTS lms_db;
CREATE DATABASE lms_db CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;
USE lms_db;

-- 1) Reference Tables
CREATE TABLE categories (
    category_id INT PRIMARY KEY AUTO_INCREMENT,
    category_name VARCHAR(80) NOT NULL UNIQUE
);

CREATE TABLE authors (
    author_id INT PRIMARY KEY AUTO_INCREMENT,
    author_name VARCHAR(120) NOT NULL UNIQUE
);

-- 2) Core Tables
CREATE TABLE books (
    book_id INT PRIMARY KEY AUTO_INCREMENT,
    title VARCHAR(200) NOT NULL,
    isbn VARCHAR(20) NULL UNIQUE,
    publication_year YEAR NULL,
    category_id INT,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMP NULL DEFAULT NULL ON UPDATE CURRENT_TIMESTAMP,
    FOREIGN KEY (category_id) REFERENCES categories(category_id)
        ON UPDATE CASCADE ON DELETE SET NULL
);

CREATE TABLE book_authors (
    book_id INT NOT NULL,
    author_id INT NOT NULL,
    PRIMARY KEY (book_id, author_id),
    FOREIGN KEY (book_id) REFERENCES books(book_id) ON DELETE CASCADE,
    FOREIGN KEY (author_id) REFERENCES authors(author_id) ON DELETE CASCADE
);

CREATE TABLE copies (
    copy_id INT PRIMARY KEY AUTO_INCREMENT,
    book_id INT NOT NULL,
    barcode VARCHAR(32) NOT NULL UNIQUE,
    status ENUM('AVAILABLE','LOANED','LOST','MAINTENANCE') DEFAULT 'AVAILABLE',
    location VARCHAR(120),
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (book_id) REFERENCES books(book_id) ON DELETE CASCADE
);

CREATE TABLE members (
    member_id INT PRIMARY KEY AUTO_INCREMENT,
    full_name VARCHAR(120) NOT NULL,
    email VARCHAR(160) NOT NULL UNIQUE,
    phone VARCHAR(30),
    join_date DATE DEFAULT (CURRENT_DATE),
    status ENUM('ACTIVE','SUSPENDED') DEFAULT 'ACTIVE'
);

CREATE TABLE loans (
    loan_id BIGINT PRIMARY KEY AUTO_INCREMENT,
    member_id INT NOT NULL,
    copy_id INT NOT NULL,
    issued_at DATETIME DEFAULT CURRENT_TIMESTAMP,
    due_at DATETIME NOT NULL,
    returned_at DATETIME,
    fine_cents INT DEFAULT 0,
    FOREIGN KEY (member_id) REFERENCES members(member_id),
    FOREIGN KEY (copy_id) REFERENCES copies(copy_id)
);

-- 3) Triggers
DELIMITER $$
CREATE TRIGGER trg_loans_before_insert
BEFORE INSERT ON loans
FOR EACH ROW
BEGIN
    DECLARE v_status VARCHAR(20);
    SELECT status INTO v_status FROM copies WHERE copy_id = NEW.copy_id;
    IF v_status <> 'AVAILABLE' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Copy is not available.';
    END IF;
    IF (SELECT status FROM members WHERE member_id = NEW.member_id) <> 'ACTIVE' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Member is not ACTIVE.';
    END IF;
END$$
DELIMITER ;

DELIMITER $$
CREATE TRIGGER trg_loans_after_insert
AFTER INSERT ON loans
FOR EACH ROW
BEGIN
    UPDATE copies SET status = 'LOANED' WHERE copy_id = NEW.copy_id;
END$$
DELIMITER ;

DELIMITER $$
CREATE TRIGGER trg_loans_after_update
AFTER UPDATE ON loans
FOR EACH ROW
BEGIN
    IF NEW.returned_at IS NOT NULL AND OLD.returned_at IS NULL THEN
        UPDATE copies SET status = 'AVAILABLE' WHERE copy_id = NEW.copy_id;
    END IF;
END$$
DELIMITER ;

-- 4) Stored Procedures
DELIMITER $$
CREATE PROCEDURE sp_checkout_book(
    IN p_member_id INT,
    IN p_copy_id INT,
    IN p_days_due INT
)
BEGIN
    DECLARE v_due DATETIME;
    SET v_due = DATE_ADD(NOW(), INTERVAL p_days_due DAY);
    INSERT INTO loans(member_id, copy_id, due_at)
    VALUES (p_member_id, p_copy_id, v_due);
    SELECT * FROM loans WHERE loan_id = LAST_INSERT_ID();
END$$
DELIMITER ;

DELIMITER $$
CREATE PROCEDURE sp_return_book(
    IN p_loan_id BIGINT
)
BEGIN
    DECLARE v_due DATETIME;
    DECLARE v_return DATETIME;
    DECLARE v_days_late INT;
    DECLARE v_fine_per_day INT DEFAULT 500; -- cents

    SELECT due_at INTO v_due FROM loans WHERE loan_id = p_loan_id;
    SET v_return = NOW();
    SET v_days_late = GREATEST(DATEDIFF(DATE(v_return), DATE(v_due)), 0);

    UPDATE loans
    SET returned_at = v_return,
        fine_cents = v_days_late * v_fine_per_day
    WHERE loan_id = p_loan_id;

    SELECT * FROM loans WHERE loan_id = p_loan_id;
END$$
DELIMITER ;

-- JSON-based version for adding a book with multiple authors
DELIMITER $$
CREATE PROCEDURE sp_add_book_with_authors_json(
    IN p_title VARCHAR(200),
    IN p_isbn VARCHAR(20),
    IN p_pub_year YEAR,
    IN p_category_name VARCHAR(80),
    IN p_authors_json JSON
)
BEGIN
    DECLARE v_category_id INT;
    DECLARE v_book_id INT;
    DECLARE i INT DEFAULT 0;
    DECLARE n INT;
    DECLARE v_author_name VARCHAR(120);
    DECLARE v_author_id INT;

    INSERT INTO categories(category_name)
    VALUES (p_category_name)
    ON DUPLICATE KEY UPDATE category_id = LAST_INSERT_ID(category_id);
    SET v_category_id = LAST_INSERT_ID();

    INSERT INTO books(title, isbn, publication_year, category_id)
    VALUES (p_title, NULLIF(p_isbn,''), p_pub_year, v_category_id);
    SET v_book_id = LAST_INSERT_ID();

    SET n = JSON_LENGTH(p_authors_json);
    WHILE i < n DO
        SET v_author_name = JSON_UNQUOTE(JSON_EXTRACT(p_authors_json, CONCAT('$[', i, ']')));
        INSERT INTO authors(author_name)
        VALUES (v_author_name)
        ON DUPLICATE KEY UPDATE author_id = LAST_INSERT_ID(author_id);
        SET v_author_id = LAST_INSERT_ID();
        INSERT IGNORE INTO book_authors(book_id, author_id) VALUES (v_book_id, v_author_id);
        SET i = i + 1;
    END WHILE;

    SELECT b.*, GROUP_CONCAT(a.author_name) AS authors
    FROM books b
    JOIN book_authors ba ON ba.book_id = b.book_id
    JOIN authors a ON a.author_id = ba.author_id
    WHERE b.book_id = v_book_id
    GROUP BY b.book_id;
END$$
DELIMITER ;

-- 5) Views
CREATE OR REPLACE VIEW v_book_catalog AS
SELECT b.book_id, b.title, b.isbn, b.publication_year, c.category_name,
       GROUP_CONCAT(a.author_name) AS authors,
       COUNT(cp.copy_id) AS total_copies,
       SUM(cp.status = 'AVAILABLE') AS available_copies
FROM books b
LEFT JOIN categories c ON c.category_id = b.category_id
LEFT JOIN book_authors ba ON ba.book_id = b.book_id
LEFT JOIN authors a ON a.author_id = ba.author_id
LEFT JOIN copies cp ON cp.book_id = b.book_id
GROUP BY b.book_id;

CREATE OR REPLACE VIEW v_overdue_loans AS
SELECT l.loan_id, m.full_name, b.title, l.due_at,
       TIMESTAMPDIFF(DAY, l.due_at, NOW()) AS days_overdue
FROM loans l
JOIN members m ON m.member_id = l.member_id
JOIN copies cp ON cp.copy_id = l.copy_id
JOIN books b ON b.book_id = cp.book_id
WHERE l.returned_at IS NULL AND l.due_at < NOW();

-- 6) Sample Data
INSERT INTO categories(category_name) VALUES
 ('Computer Science'), ('Fiction'), ('History');

INSERT INTO authors(author_name) VALUES
 ('Robert C. Martin'), ('J.K. Rowling');

INSERT INTO books(title, isbn, publication_year, category_id)
VALUES
 ('Clean Code', '9780132350884', 2008, 1),
 ('Harry Potter', '9780747532699', 1997, 2);

INSERT INTO book_authors VALUES (1, 1), (2, 2);

INSERT INTO copies(book_id, barcode, status, location)
VALUES
 (1, 'BC000001', 'AVAILABLE', 'Main Shelf'),
 (1, 'BC000002', 'AVAILABLE', 'Main Shelf'),
 (2, 'BC000003', 'AVAILABLE', 'Main Shelf');

INSERT INTO members(full_name, email, phone)
VALUES
 ('Aarav Sharma', 'aarav@example.com', '+91-90000-00001'),
 ('Diya Patel', 'diya@example.com', '+91-90000-00002');

-- Demo Loan
CALL sp_checkout_book(1, 1, 7);
