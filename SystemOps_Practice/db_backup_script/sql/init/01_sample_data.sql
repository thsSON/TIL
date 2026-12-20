-- 백업/복원 실습용 샘플 데이터

CREATE DATABASE IF NOT EXISTS shop DEFAULT CHARACTER SET utf8mb4;
USE shop;

CREATE TABLE customers (
  id         INT AUTO_INCREMENT PRIMARY KEY,
  name       VARCHAR(50)  NOT NULL,
  email      VARCHAR(100) NOT NULL UNIQUE,
  created_at DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP
) ENGINE=InnoDB;

CREATE TABLE orders (
  id          INT AUTO_INCREMENT PRIMARY KEY,
  customer_id INT            NOT NULL,
  amount      DECIMAL(10, 2) NOT NULL,
  ordered_at  DATETIME       NOT NULL DEFAULT CURRENT_TIMESTAMP,
  FOREIGN KEY (customer_id) REFERENCES customers (id)
) ENGINE=InnoDB;

INSERT INTO customers (name, email) VALUES
  ('김철수', 'chulsoo@example.com'),
  ('이영희', 'younghee@example.com'),
  ('박민수', 'minsoo@example.com');

INSERT INTO orders (customer_id, amount) VALUES
  (1, 15000.00), (1, 32000.00), (2, 8900.00), (3, 120000.00);

-- 루틴·트리거도 백업되는지 확인하기 위한 객체
DELIMITER //
CREATE PROCEDURE customer_total(IN p_customer_id INT)
BEGIN
  SELECT customer_id, SUM(amount) AS total FROM orders WHERE customer_id = p_customer_id GROUP BY customer_id;
END //
DELIMITER ;

CREATE DATABASE IF NOT EXISTS hr DEFAULT CHARACTER SET utf8mb4;
USE hr;

CREATE TABLE employees (
  id         INT AUTO_INCREMENT PRIMARY KEY,
  name       VARCHAR(50) NOT NULL,
  department VARCHAR(50) NOT NULL,
  hired_on   DATE        NOT NULL
) ENGINE=InnoDB;

INSERT INTO employees (name, department, hired_on) VALUES
  ('최지은', 'IT', '2022-03-02'),
  ('정우성', '보안', '2023-07-17'),
  ('한소희', '인사', '2021-11-01');
