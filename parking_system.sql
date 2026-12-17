-- ============================================================
-- PARKING MANAGEMENT SYSTEM (MySQL Database Script)
-- ============================================================

DROP DATABASE IF EXISTS parking_db;
CREATE DATABASE parking_db CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
USE parking_db;
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci;

-- ------------------------------------------------------------
-- 1. TABLES
-- ------------------------------------------------------------

CREATE TABLE customers (
    customer_id INT AUTO_INCREMENT PRIMARY KEY,
    full_name VARCHAR(100) NOT NULL,
    phone VARCHAR(20) NOT NULL,
    plate_number VARCHAR(20) NOT NULL UNIQUE,
    vehicle_type ENUM('Car', 'Motorcycle', 'Van') NOT NULL DEFAULT 'Car',
    created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE subscriptions (
    subscription_id INT AUTO_INCREMENT PRIMARY KEY,
    customer_id INT NOT NULL,
    plan_name ENUM('Monthly', 'Quarterly', 'Annual') NOT NULL DEFAULT 'Monthly',
    start_date DATE NOT NULL,
    end_date DATE NOT NULL,
    monthly_fee DECIMAL(10, 2) NOT NULL,
    status ENUM('Active', 'Expired', 'Cancelled') NOT NULL DEFAULT 'Active',
    FOREIGN KEY (customer_id) REFERENCES customers(customer_id) ON DELETE CASCADE
) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE parking_areas (
    area_id INT AUTO_INCREMENT PRIMARY KEY,
    area_name VARCHAR(50) NOT NULL UNIQUE
) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE parking_slots (
    slot_id INT AUTO_INCREMENT PRIMARY KEY,
    slot_code VARCHAR(10) NOT NULL UNIQUE,
    vehicle_type ENUM('Car', 'Motorcycle', 'Van') NOT NULL DEFAULT 'Car',
    area_id INT NOT NULL,
    floor_level VARCHAR(20) NOT NULL DEFAULT 'Floor 1',
    status ENUM('Available', 'Occupied', 'Maintenance') NOT NULL DEFAULT 'Available',
    FOREIGN KEY (area_id) REFERENCES parking_areas(area_id)
) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE parking_tickets (
    ticket_id INT AUTO_INCREMENT PRIMARY KEY,
    reference_no VARCHAR(12) NULL UNIQUE,
    plate_number VARCHAR(20) NOT NULL,
    vehicle_type ENUM('Car', 'Motorcycle', 'Van') NOT NULL,
    slot_id INT NOT NULL,
    customer_id INT NULL,
    entry_time DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
    exit_time DATETIME NULL,
    total_hours INT NULL,
    parking_type ENUM('Hourly', 'Whole Day', 'Overnight') NULL,
    penalty_amount DECIMAL(10, 2) NOT NULL DEFAULT 0.00,
    fee_amount DECIMAL(10, 2) NOT NULL DEFAULT 0.00,
    ticket_status ENUM('Parked', 'Completed') NOT NULL DEFAULT 'Parked',
    FOREIGN KEY (slot_id) REFERENCES parking_slots(slot_id),
    FOREIGN KEY (customer_id) REFERENCES customers(customer_id) ON DELETE SET NULL
) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE activity_logs (
    log_id INT AUTO_INCREMENT PRIMARY KEY,
    action_type VARCHAR(30) NOT NULL,
    description VARCHAR(255) NOT NULL,
    logged_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE rates (
    rate_id INT AUTO_INCREMENT PRIMARY KEY,
    vehicle_type ENUM('Car', 'Motorcycle', 'Van') NOT NULL UNIQUE,
    rate_per_hour DECIMAL(10, 2) NOT NULL,
    whole_day_rate DECIMAL(10, 2) NOT NULL,
    overnight_rate DECIMAL(10, 2) NOT NULL,
    penalty_amount DECIMAL(10, 2) NOT NULL
) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ------------------------------------------------------------
-- 2. FUNCTIONS (Subscription status, parking type, penalty & fee)
-- ------------------------------------------------------------

DELIMITER //

-- Returns 'Active', 'Expired', or 'None' based on latest subscription dates and status
CREATE FUNCTION fn_CheckSubscriptionStatus(p_plate VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci)
RETURNS VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci
DETERMINISTIC
READS SQL DATA
BEGIN
    DECLARE v_status VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci DEFAULT NULL;
    DECLARE v_start DATE DEFAULT NULL;
    DECLARE v_end DATE DEFAULT NULL;
    DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_status = NULL;

    IF p_plate IS NULL OR TRIM(p_plate) = '' THEN
        RETURN 'None';
    END IF;

    SELECT s.status, s.start_date, s.end_date
    INTO v_status, v_start, v_end
    FROM customers c
    INNER JOIN subscriptions s ON c.customer_id = s.customer_id
    WHERE c.plate_number = (UPPER(TRIM(p_plate)) COLLATE utf8mb4_unicode_ci)
    ORDER BY s.subscription_id DESC
    LIMIT 1;

    IF v_status IS NULL OR v_status = 'Cancelled' THEN
        RETURN 'None';
    END IF;

    IF v_status = 'Active' AND CURDATE() BETWEEN v_start AND v_end THEN
        RETURN 'Active';
    END IF;

    RETURN 'Expired';
END //

-- Determines parking type ('Hourly', 'Whole Day', or 'Overnight')
CREATE FUNCTION fn_GetParkingType(
    p_entry_time DATETIME,
    p_exit_time DATETIME
)
RETURNS VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci
DETERMINISTIC
NO SQL
BEGIN
    -- Threshold in hours for whole-day parking (easy to adjust)
    DECLARE c_whole_day_hours INT DEFAULT 12;
    DECLARE v_minutes INT;
    DECLARE v_crosses_midnight TINYINT;

    SET v_minutes = GREATEST(0, TIMESTAMPDIFF(MINUTE, p_entry_time, p_exit_time));
    SET v_crosses_midnight = IF(DATE(p_exit_time) > DATE(p_entry_time), 1, 0);

    IF v_crosses_midnight = 1 THEN
        RETURN 'Overnight';
    END IF;

    IF v_minutes >= (c_whole_day_hours * 60) THEN
        RETURN 'Whole Day';
    END IF;

    RETURN 'Hourly';
END //

-- Returns overnight penalty when a 12+ hour stay crosses midnight
CREATE FUNCTION fn_GetPenalty(
    p_vehicle_type VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci,
    p_entry_time DATETIME,
    p_exit_time DATETIME
)
RETURNS DECIMAL(10, 2)
DETERMINISTIC
READS SQL DATA
BEGIN
    -- Threshold in hours before midnight crossing triggers a penalty
    DECLARE c_whole_day_hours INT DEFAULT 12;
    DECLARE v_minutes INT;
    DECLARE v_crosses_midnight TINYINT;
    DECLARE v_penalty DECIMAL(10, 2) DEFAULT 0.00;
    DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_penalty = 0.00;

    SET v_minutes = GREATEST(0, TIMESTAMPDIFF(MINUTE, p_entry_time, p_exit_time));
    SET v_crosses_midnight = IF(DATE(p_exit_time) > DATE(p_entry_time), 1, 0);

    IF v_minutes >= (c_whole_day_hours * 60) AND v_crosses_midnight = 1 THEN
        SELECT penalty_amount INTO v_penalty
        FROM rates
        WHERE vehicle_type = (p_vehicle_type COLLATE utf8mb4_unicode_ci)
        LIMIT 1;

        RETURN IFNULL(v_penalty, 0.00);
    END IF;

    RETURN 0.00;
END //

-- Calculates total parking fee using fn_GetParkingType, fn_GetPenalty, and rates table
CREATE FUNCTION fn_CalculateParkingFee(
    p_vehicle_type VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci,
    p_entry_time DATETIME,
    p_exit_time DATETIME,
    p_is_subscriber TINYINT
)
RETURNS DECIMAL(10, 2)
DETERMINISTIC
READS SQL DATA
BEGIN
    DECLARE v_hours INT;
    DECLARE v_parking_type VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci;
    DECLARE v_penalty DECIMAL(10, 2) DEFAULT 0.00;
    DECLARE v_hourly DECIMAL(10, 2) DEFAULT 40.00;
    DECLARE v_whole_day DECIMAL(10, 2) DEFAULT 300.00;
    DECLARE v_overnight DECIMAL(10, 2) DEFAULT 400.00;
    DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_hourly = 40.00;

    IF p_is_subscriber = 1 THEN
        RETURN 0.00;
    END IF;

    SET v_parking_type = fn_GetParkingType(p_entry_time, p_exit_time);
    SET v_penalty = fn_GetPenalty(p_vehicle_type, p_entry_time, p_exit_time);

    SELECT rate_per_hour, whole_day_rate, overnight_rate
    INTO v_hourly, v_whole_day, v_overnight
    FROM rates
    WHERE vehicle_type = (p_vehicle_type COLLATE utf8mb4_unicode_ci)
    LIMIT 1;

    IF v_parking_type = 'Whole Day' THEN
        RETURN IFNULL(v_whole_day, 300.00);
    END IF;

    IF v_parking_type = 'Overnight' THEN
        RETURN IFNULL(v_overnight, 400.00) + v_penalty;
    END IF;

    SET v_hours = GREATEST(1, CEIL(TIMESTAMPDIFF(MINUTE, p_entry_time, p_exit_time) / 60));
    RETURN v_hours * IFNULL(v_hourly, 40.00);
END //

-- ------------------------------------------------------------
-- 3. TRIGGERS (Automatic slot status updates & audit logs)
-- ------------------------------------------------------------

-- Mark slot as Occupied and record log when a vehicle enters
CREATE TRIGGER trg_after_ticket_insert
AFTER INSERT ON parking_tickets
FOR EACH ROW
BEGIN
    UPDATE parking_slots
    SET status = 'Occupied'
    WHERE slot_id = NEW.slot_id;

    INSERT INTO activity_logs (action_type, description)
    VALUES (
        'ENTRY',
        CONCAT(NEW.vehicle_type, ' (', NEW.plate_number, ') parked at slot ID ', NEW.slot_id)
    );
END //

-- Mark slot as Available and record log when a vehicle exits
CREATE TRIGGER trg_after_ticket_update
AFTER UPDATE ON parking_tickets
FOR EACH ROW
BEGIN
    IF OLD.ticket_status = 'Parked' AND NEW.ticket_status = 'Completed' THEN
        UPDATE parking_slots
        SET status = 'Available'
        WHERE slot_id = NEW.slot_id;

        INSERT INTO activity_logs (action_type, description)
        VALUES (
            'EXIT',
            CONCAT(NEW.plate_number, ' exited from slot ID ', NEW.slot_id, ' | Fee: ', FORMAT(NEW.fee_amount, 2))
        );
    END IF;
END //

-- Set subscription status automatically on insert based on end_date
CREATE TRIGGER trg_before_subscription_insert
BEFORE INSERT ON subscriptions
FOR EACH ROW
BEGIN
    IF NEW.status <> 'Cancelled' AND NEW.end_date < CURDATE() THEN
        SET NEW.status = 'Expired';
    END IF;
END //

-- ------------------------------------------------------------
-- 4. STORED PROCEDURES (All business logic lives here)
-- ------------------------------------------------------------

-- 4.1 Dashboard summary metrics + recent activity logs
CREATE PROCEDURE sp_get_dashboard_summary()
BEGIN
    SELECT
        COUNT(*) AS total_slots,
        SUM(CASE WHEN status = 'Available' THEN 1 ELSE 0 END) AS available_slots,
        SUM(CASE WHEN status = 'Occupied' THEN 1 ELSE 0 END) AS occupied_slots,
        SUM(CASE WHEN status = 'Maintenance' THEN 1 ELSE 0 END) AS maintenance_slots,
        (SELECT COUNT(*) FROM parking_tickets WHERE ticket_status = 'Parked') AS active_parked,
        (SELECT COUNT(*) FROM subscriptions WHERE status = 'Active' AND CURDATE() BETWEEN start_date AND end_date) AS active_subscribers,
        IFNULL((SELECT SUM(fee_amount) FROM parking_tickets WHERE ticket_status = 'Completed' AND DATE(exit_time) = CURDATE()), 0.00) AS today_revenue,
        IFNULL((SELECT SUM(fee_amount) FROM parking_tickets WHERE ticket_status = 'Completed'), 0.00) AS total_revenue
    FROM parking_slots;

    SELECT log_id, action_type, description, logged_at
    FROM activity_logs
    ORDER BY log_id DESC
    LIMIT 10;
END //

-- 4.2 Assign or validate a parking slot (optionally restricted to an area)
CREATE PROCEDURE sp_AssignParkingSlot(
    IN p_vehicle_type VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci,
    IN p_slot_id INT,
    IN p_area_id INT,
    OUT o_slot_id INT
)
BEGIN
    DECLARE v_slot_status VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci DEFAULT NULL;
    DECLARE v_slot_vtype VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci DEFAULT NULL;
    DECLARE v_slot_area INT DEFAULT NULL;

    SET o_slot_id = NULL;

    IF p_slot_id IS NULL OR p_slot_id = 0 THEN
        IF p_area_id IS NULL OR p_area_id = 0 THEN
            SET o_slot_id = (
                SELECT slot_id
                FROM parking_slots
                WHERE status = 'Available'
                  AND vehicle_type = (p_vehicle_type COLLATE utf8mb4_unicode_ci)
                ORDER BY slot_id
                LIMIT 1
            );

            IF o_slot_id IS NULL THEN
                SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'No available slots for this vehicle type.';
            END IF;
        ELSE
            SET o_slot_id = (
                SELECT slot_id
                FROM parking_slots
                WHERE status = 'Available'
                  AND vehicle_type = (p_vehicle_type COLLATE utf8mb4_unicode_ci)
                  AND area_id = p_area_id
                ORDER BY slot_id
                LIMIT 1
            );

            IF o_slot_id IS NULL THEN
                SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'No available slots for this vehicle type in the selected area.';
            END IF;
        END IF;
    ELSE
        SELECT status, vehicle_type, area_id
        INTO v_slot_status, v_slot_vtype, v_slot_area
        FROM parking_slots
        WHERE slot_id = p_slot_id;

        IF v_slot_status IS NULL THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Selected slot does not exist.';
        END IF;

        IF v_slot_status <> 'Available' THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Selected slot is not available.';
        END IF;

        IF v_slot_vtype <> (p_vehicle_type COLLATE utf8mb4_unicode_ci) THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Selected slot does not match the vehicle type.';
        END IF;

        IF p_area_id IS NOT NULL AND p_area_id > 0 AND v_slot_area <> p_area_id THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Selected slot does not belong to the selected area.';
        END IF;

        SET o_slot_id = p_slot_id;
    END IF;
END //

-- 4.3 Vehicle Entry (p_slot_id NULL = auto-assign; p_area_id NULL = any area)
CREATE PROCEDURE sp_RegisterVehicleEntry(
    IN p_plate VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci,
    IN p_vehicle_type VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci,
    IN p_slot_id INT,
    IN p_area_id INT
)
BEGIN
    DECLARE v_plate VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci;
    DECLARE v_already_parked INT DEFAULT 0;
    DECLARE v_slot_id INT DEFAULT NULL;
    DECLARE v_customer_id INT DEFAULT NULL;

    SET v_plate = UPPER(TRIM(p_plate)) COLLATE utf8mb4_unicode_ci;

    IF v_plate IS NULL OR v_plate = '' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Plate number is required.';
    END IF;

    IF (p_vehicle_type COLLATE utf8mb4_unicode_ci) NOT IN ('Car', 'Motorcycle', 'Van') THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Invalid vehicle type.';
    END IF;

    -- Prevent duplicate active entry for the same plate
    SELECT COUNT(*) INTO v_already_parked
    FROM parking_tickets
    WHERE plate_number = v_plate AND ticket_status = 'Parked';

    IF v_already_parked > 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'This vehicle is already parked inside.';
    END IF;

    -- Auto-pick or validate the parking slot
    CALL sp_AssignParkingSlot(p_vehicle_type, p_slot_id, p_area_id, v_slot_id);

    -- Link customer if plate belongs to a registered customer
    SET v_customer_id = (
        SELECT customer_id
        FROM customers
        WHERE plate_number = v_plate
        LIMIT 1
    );

    INSERT INTO parking_tickets (plate_number, vehicle_type, slot_id, customer_id)
    VALUES (v_plate, p_vehicle_type, v_slot_id, v_customer_id);

    -- Return created ticket details
    SELECT
        t.ticket_id,
        t.plate_number,
        t.vehicle_type,
        s.slot_code,
        s.floor_level,
        a.area_name,
        t.entry_time,
        IF(fn_CheckSubscriptionStatus(t.plate_number) = 'Active', 1, 0) AS is_subscriber
    FROM parking_tickets t
    INNER JOIN parking_slots s ON t.slot_id = s.slot_id
    INNER JOIN parking_areas a ON s.area_id = a.area_id
    WHERE t.ticket_id = LAST_INSERT_ID();
END //

-- 4.4 Slot Monitoring (pass NULL or 'ALL' to see all slots)
CREATE PROCEDURE sp_get_slots(IN p_status VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci)
BEGIN
    SELECT
        s.slot_id,
        s.slot_code,
        s.vehicle_type,
        s.area_id,
        a.area_name,
        s.floor_level,
        s.status,
        t.ticket_id,
        t.plate_number,
        t.entry_time,
        IF(fn_CheckSubscriptionStatus(t.plate_number) = 'Active', 1, 0) AS is_subscriber
    FROM parking_slots s
    INNER JOIN parking_areas a ON s.area_id = a.area_id
    LEFT JOIN parking_tickets t
        ON s.slot_id = t.slot_id AND t.ticket_status = 'Parked'
    WHERE p_status IS NULL
       OR p_status = ''
       OR (p_status COLLATE utf8mb4_unicode_ci) = 'ALL'
       OR s.status = (p_status COLLATE utf8mb4_unicode_ci)
    ORDER BY a.area_id, s.slot_code;
END //

-- 4.5 Area Summary (total, available, and available per vehicle type)
CREATE PROCEDURE sp_get_area_summary()
BEGIN
    SELECT
        a.area_id,
        a.area_name,
        COUNT(s.slot_id) AS total_slots,
        IFNULL(SUM(CASE WHEN s.status = 'Available' THEN 1 ELSE 0 END), 0) AS available_slots,
        IFNULL(SUM(CASE WHEN s.status = 'Available' AND s.vehicle_type = 'Car' THEN 1 ELSE 0 END), 0) AS available_car,
        IFNULL(SUM(CASE WHEN s.status = 'Available' AND s.vehicle_type = 'Motorcycle' THEN 1 ELSE 0 END), 0) AS available_motorcycle,
        IFNULL(SUM(CASE WHEN s.status = 'Available' AND s.vehicle_type = 'Van' THEN 1 ELSE 0 END), 0) AS available_van
    FROM parking_areas a
    LEFT JOIN parking_slots s ON a.area_id = s.area_id
    GROUP BY a.area_id, a.area_name
    ORDER BY a.area_id;
END //

-- 4.6 Update Slot Status (toggle between Available and Maintenance)
CREATE PROCEDURE sp_update_slot_status(
    IN p_slot_id INT,
    IN p_status VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci
)
BEGIN
    DECLARE v_current_status VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci DEFAULT NULL;

    SET v_current_status = (SELECT status FROM parking_slots WHERE slot_id = p_slot_id);

    IF v_current_status IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Slot not found.';
    END IF;

    IF v_current_status = 'Occupied' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Cannot change status of an occupied slot.';
    END IF;

    IF (p_status COLLATE utf8mb4_unicode_ci) NOT IN ('Available', 'Maintenance') THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Status must be Available or Maintenance.';
    END IF;

    UPDATE parking_slots
    SET status = (p_status COLLATE utf8mb4_unicode_ci)
    WHERE slot_id = p_slot_id;

    INSERT INTO activity_logs (action_type, description)
    VALUES ('SLOT', CONCAT('Slot ID ', p_slot_id, ' set to ', p_status));

    SELECT * FROM parking_slots WHERE slot_id = p_slot_id;
END //

-- 4.7 List currently parked vehicles with live estimated fee (for Vehicle Exit page)
CREATE PROCEDURE sp_get_active_tickets()
BEGIN
    SELECT
        t.ticket_id,
        t.plate_number,
        t.vehicle_type,
        s.slot_code,
        s.floor_level,
        a.area_name,
        t.entry_time,
        GREATEST(1, CEIL(TIMESTAMPDIFF(MINUTE, t.entry_time, NOW()) / 60)) AS estimated_hours,
        IF(fn_CheckSubscriptionStatus(t.plate_number) = 'Active', 1, 0) AS is_subscriber,
        fn_CalculateParkingFee(
            t.vehicle_type,
            t.entry_time,
            NOW(),
            IF(fn_CheckSubscriptionStatus(t.plate_number) = 'Active', 1, 0)
        ) AS estimated_fee
    FROM parking_tickets t
    INNER JOIN parking_slots s ON t.slot_id = s.slot_id
    INNER JOIN parking_areas a ON s.area_id = a.area_id
    WHERE t.ticket_status = 'Parked'
    ORDER BY t.entry_time DESC;
END //

-- 4.8 Vehicle Exit (compute parking type, penalty, fee, unique reference_no, complete ticket)
CREATE PROCEDURE sp_ProcessVehicleExit(IN p_plate VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci)
BEGIN
    DECLARE v_plate VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci;
    DECLARE v_ticket_id INT DEFAULT NULL;
    DECLARE v_vehicle_type VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci;
    DECLARE v_entry_time DATETIME;
    DECLARE v_exit_time DATETIME;
    DECLARE v_is_sub TINYINT;
    DECLARE v_hours INT;
    DECLARE v_parking_type VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci;
    DECLARE v_penalty DECIMAL(10, 2);
    DECLARE v_fee DECIMAL(10, 2);
    DECLARE v_chars VARCHAR(36) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci DEFAULT 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
    DECLARE v_ref VARCHAR(12) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci;
    DECLARE v_ref_exists INT DEFAULT 1;
    DECLARE v_i INT;

    SET v_plate = UPPER(TRIM(p_plate)) COLLATE utf8mb4_unicode_ci;

    IF v_plate IS NULL OR v_plate = '' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Plate number is required.';
    END IF;

    SET v_ticket_id = (
        SELECT ticket_id
        FROM parking_tickets
        WHERE plate_number = v_plate AND ticket_status = 'Parked'
        LIMIT 1
    );

    IF v_ticket_id IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'No active parking ticket found for this plate.';
    END IF;

    SELECT vehicle_type, entry_time
    INTO v_vehicle_type, v_entry_time
    FROM parking_tickets
    WHERE ticket_id = v_ticket_id;

    SET v_exit_time = NOW();
    SET v_is_sub = IF(fn_CheckSubscriptionStatus(v_plate) = 'Active', 1, 0);
    SET v_hours = GREATEST(1, CEIL(TIMESTAMPDIFF(MINUTE, v_entry_time, v_exit_time) / 60));
    SET v_parking_type = fn_GetParkingType(v_entry_time, v_exit_time);
    SET v_penalty = IF(v_is_sub = 1, 0.00, fn_GetPenalty(v_vehicle_type, v_entry_time, v_exit_time));
    SET v_fee = fn_CalculateParkingFee(v_vehicle_type, v_entry_time, v_exit_time, v_is_sub);

    -- Generate a unique 12-character uppercase alphanumeric reference number
    REPEAT
        SET v_ref = '';
        SET v_i = 1;
        WHILE v_i <= 12 DO
            SET v_ref = CONCAT(v_ref, SUBSTRING(v_chars, FLOOR(1 + RAND() * 36), 1));
            SET v_i = v_i + 1;
        END WHILE;

        SELECT COUNT(*) INTO v_ref_exists
        FROM parking_tickets
        WHERE reference_no = v_ref;
    UNTIL v_ref_exists = 0 END REPEAT;

    UPDATE parking_tickets
    SET exit_time = v_exit_time,
        total_hours = v_hours,
        parking_type = v_parking_type,
        penalty_amount = v_penalty,
        fee_amount = v_fee,
        reference_no = v_ref,
        ticket_status = 'Completed'
    WHERE ticket_id = v_ticket_id;

    -- Return exit receipt
    SELECT
        t.ticket_id,
        t.reference_no,
        t.plate_number,
        t.vehicle_type,
        s.slot_code,
        a.area_name,
        t.entry_time,
        t.exit_time,
        t.total_hours,
        t.parking_type,
        t.penalty_amount,
        t.fee_amount,
        v_is_sub AS is_subscriber
    FROM parking_tickets t
    INNER JOIN parking_slots s ON t.slot_id = s.slot_id
    INNER JOIN parking_areas a ON s.area_id = a.area_id
    WHERE t.ticket_id = v_ticket_id;
END //

-- 4.9 List Customers and their latest Subscription (status computed from dates)
CREATE PROCEDURE sp_get_customers()
BEGIN
    SELECT
        c.customer_id,
        c.full_name,
        c.phone,
        c.plate_number,
        c.vehicle_type,
        s.subscription_id,
        s.plan_name,
        s.start_date,
        s.end_date,
        s.monthly_fee,
        fn_CheckSubscriptionStatus(c.plate_number) AS status
    FROM customers c
    LEFT JOIN subscriptions s
        ON s.subscription_id = (
            SELECT MAX(s2.subscription_id)
            FROM subscriptions s2
            WHERE s2.customer_id = c.customer_id
        )
    ORDER BY c.customer_id DESC;
END //

-- 4.10 Register a Customer + Subscription (rejects overlapping active subscriptions)
CREATE PROCEDURE sp_RegisterSubscription(
    IN p_full_name VARCHAR(100) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci,
    IN p_phone VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci,
    IN p_plate VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci,
    IN p_vehicle_type VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci,
    IN p_plan_name VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci
)
BEGIN
    DECLARE v_plate VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci;
    DECLARE v_customer_id INT DEFAULT NULL;
    DECLARE v_months INT DEFAULT 1;
    DECLARE v_fee DECIMAL(10, 2) DEFAULT 1500.00;
    DECLARE v_start DATE;
    DECLARE v_end DATE;
    DECLARE v_overlap_count INT DEFAULT 0;
    DECLARE v_sub_id INT;

    SET v_plate = UPPER(TRIM(p_plate)) COLLATE utf8mb4_unicode_ci;

    IF TRIM(p_full_name) = '' OR TRIM(p_phone) = '' OR v_plate = '' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Name, phone, and plate number are required.';
    END IF;

    CASE (p_plan_name COLLATE utf8mb4_unicode_ci)
        WHEN 'Quarterly' THEN
            SET v_months = 3;
            SET v_fee = 4000.00;
        WHEN 'Annual' THEN
            SET v_months = 12;
            SET v_fee = 15000.00;
        ELSE
            SET p_plan_name = 'Monthly';
            SET v_months = 1;
            SET v_fee = 1500.00;
    END CASE;

    SET v_start = CURDATE();
    SET v_end = DATE_ADD(v_start, INTERVAL v_months MONTH);

    SET v_customer_id = (
        SELECT customer_id
        FROM customers
        WHERE plate_number = v_plate
        LIMIT 1
    );

    IF v_customer_id IS NULL THEN
        INSERT INTO customers (full_name, phone, plate_number, vehicle_type)
        VALUES (TRIM(p_full_name), TRIM(p_phone), v_plate, p_vehicle_type);

        SET v_customer_id = LAST_INSERT_ID();
    ELSE
        -- Reject if customer already has an active subscription overlapping the new period
        SELECT COUNT(*) INTO v_overlap_count
        FROM subscriptions
        WHERE customer_id = v_customer_id
          AND status = 'Active'
          AND start_date <= v_end
          AND end_date >= v_start;

        IF v_overlap_count > 0 THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Customer already has an active subscription overlapping this period.';
        END IF;
    END IF;

    INSERT INTO subscriptions (customer_id, plan_name, start_date, end_date, monthly_fee, status)
    VALUES (v_customer_id, p_plan_name, v_start, v_end, v_fee, 'Active');

    SET v_sub_id = LAST_INSERT_ID();

    INSERT INTO activity_logs (action_type, description)
    VALUES ('SUBSCRIPTION', CONCAT('New ', p_plan_name, ' plan for ', v_plate));

    SELECT
        c.customer_id,
        c.full_name,
        c.phone,
        c.plate_number,
        c.vehicle_type,
        s.subscription_id,
        s.plan_name,
        s.start_date,
        s.end_date,
        s.monthly_fee,
        fn_CheckSubscriptionStatus(c.plate_number) AS status
    FROM customers c
    INNER JOIN subscriptions s ON s.subscription_id = v_sub_id
    WHERE c.customer_id = v_customer_id;
END //

-- 4.11 Renew or Cancel a Subscription
CREATE PROCEDURE sp_update_subscription_status(
    IN p_subscription_id INT,
    IN p_action VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci
)
BEGIN
    DECLARE v_plan VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci DEFAULT NULL;
    DECLARE v_end DATE;
    DECLARE v_months INT DEFAULT 1;

    SELECT plan_name, end_date
    INTO v_plan, v_end
    FROM subscriptions
    WHERE subscription_id = p_subscription_id;

    IF v_plan IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Subscription not found.';
    END IF;

    IF (p_action COLLATE utf8mb4_unicode_ci) = 'Renew' THEN
        CASE v_plan
            WHEN 'Quarterly' THEN SET v_months = 3;
            WHEN 'Annual' THEN SET v_months = 12;
            ELSE SET v_months = 1;
        END CASE;

        UPDATE subscriptions
        SET start_date = CURDATE(),
            end_date = DATE_ADD(GREATEST(CURDATE(), v_end), INTERVAL v_months MONTH),
            status = 'Active'
        WHERE subscription_id = p_subscription_id;

        INSERT INTO activity_logs (action_type, description)
        VALUES ('SUBSCRIPTION', CONCAT('Renewed subscription ID ', p_subscription_id));
    ELSEIF (p_action COLLATE utf8mb4_unicode_ci) = 'Cancel' THEN
        UPDATE subscriptions
        SET status = 'Cancelled'
        WHERE subscription_id = p_subscription_id;

        INSERT INTO activity_logs (action_type, description)
        VALUES ('SUBSCRIPTION', CONCAT('Cancelled subscription ID ', p_subscription_id));
    ELSE
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Action must be Renew or Cancel.';
    END IF;

    SELECT * FROM subscriptions WHERE subscription_id = p_subscription_id;
END //

-- 4.12 Update a Customer's name and phone number
CREATE PROCEDURE sp_UpdateCustomer(
    IN p_customer_id INT,
    IN p_full_name VARCHAR(100) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci,
    IN p_phone VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci
)
BEGIN
    DECLARE v_exists INT DEFAULT 0;

    IF p_customer_id IS NULL OR p_customer_id <= 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Valid customer ID is required.';
    END IF;

    IF TRIM(IFNULL(p_full_name, '')) = '' OR TRIM(IFNULL(p_phone, '')) = '' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Full name and phone number are required.';
    END IF;

    SELECT COUNT(*) INTO v_exists
    FROM customers
    WHERE customer_id = p_customer_id;

    IF v_exists = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Customer not found.';
    END IF;

    UPDATE customers
    SET full_name = TRIM(p_full_name),
        phone = TRIM(p_phone)
    WHERE customer_id = p_customer_id;

    INSERT INTO activity_logs (action_type, description)
    VALUES ('CUSTOMER', CONCAT('Updated customer ID ', p_customer_id, ' (', TRIM(p_full_name), ')'));

    SELECT customer_id, full_name, phone, plate_number, vehicle_type, created_at
    FROM customers
    WHERE customer_id = p_customer_id;
END //

DELIMITER ;

-- ------------------------------------------------------------
-- 5. SAMPLE DATA
-- ------------------------------------------------------------

INSERT INTO rates (vehicle_type, rate_per_hour, whole_day_rate, overnight_rate, penalty_amount) VALUES
('Motorcycle', 20.00, 150.00, 200.00, 100.00),
('Car', 40.00, 300.00, 400.00, 200.00),
('Van', 60.00, 450.00, 600.00, 300.00);

INSERT INTO parking_areas (area_name) VALUES
('Gaisano'),
('Robinson');

-- Keep original slot_ids (1..10): A1,A2,A3,M1,V1 -> Gaisano (1); A4,A5,M2,M3,V2 -> Robinson (2)
INSERT INTO parking_slots (slot_code, vehicle_type, area_id, floor_level, status) VALUES
('A1', 'Car', 1, 'Floor 1', 'Available'),
('A2', 'Car', 1, 'Floor 1', 'Available'),
('A3', 'Car', 1, 'Floor 1', 'Available'),
('A4', 'Car', 2, 'Floor 1', 'Available'),
('A5', 'Car', 2, 'Floor 1', 'Maintenance'),
('M1', 'Motorcycle', 1, 'Floor 1', 'Available'),
('M2', 'Motorcycle', 2, 'Floor 1', 'Available'),
('M3', 'Motorcycle', 2, 'Floor 1', 'Available'),
('V1', 'Van', 1, 'Floor 2', 'Available'),
('V2', 'Van', 2, 'Floor 2', 'Available');

INSERT INTO customers (full_name, phone, plate_number, vehicle_type) VALUES
('Juan Dela Cruz', '09171234567', 'ABC-1234', 'Car'),
('Maria Santos', '09182345678', 'XYZ-5678', 'Motorcycle'),
('Pedro Reyes', '09193456789', 'VAN-9012', 'Van');

INSERT INTO subscriptions (customer_id, plan_name, start_date, end_date, monthly_fee, status) VALUES
(1, 'Monthly', DATE_SUB(CURDATE(), INTERVAL 10 DAY), DATE_ADD(CURDATE(), INTERVAL 20 DAY), 1500.00, 'Active'),
(2, 'Quarterly', DATE_SUB(CURDATE(), INTERVAL 5 DAY), DATE_ADD(CURDATE(), INTERVAL 85 DAY), 4000.00, 'Active'),
(3, 'Monthly', DATE_SUB(CURDATE(), INTERVAL 40 DAY), DATE_SUB(CURDATE(), INTERVAL 10 DAY), 1500.00, 'Active');

-- Sample tickets inserted directly (triggers update slot status and activity logs without result sets)
INSERT INTO parking_tickets (plate_number, vehicle_type, slot_id, customer_id, entry_time, ticket_status) VALUES
('ABC-1234', 'Car', 1, 1, NOW(), 'Parked'),
('NON-4444', 'Car', 2, NULL, NOW(), 'Parked'),
('MOTO-777', 'Motorcycle', 6, NULL, DATE_SUB(NOW(), INTERVAL 3 HOUR), 'Parked');

-- Complete the sample motorcycle ticket from 3 hours ago with Hourly rate and reference_no
UPDATE parking_tickets
SET exit_time = NOW(),
    total_hours = 3,
    parking_type = 'Hourly',
    penalty_amount = 0.00,
    fee_amount = 60.00,
    reference_no = 'REFMOTO00001',
    ticket_status = 'Completed'
WHERE plate_number = 'MOTO-777' AND ticket_status = 'Parked';

-- ------------------------------------------------------------
-- 6. TEST QUERIES (Uncomment to test in MySQL Workbench)
-- ------------------------------------------------------------

-- Fee for 5 hours same day (Car = 5 * 40.00 = 200.00, Hourly)
-- SELECT fn_GetParkingType('2026-01-10 08:00:00', '2026-01-10 13:00:00') AS type_5hr,
--        fn_GetPenalty('Car', '2026-01-10 08:00:00', '2026-01-10 13:00:00') AS penalty_5hr,
--        fn_CalculateParkingFee('Car', '2026-01-10 08:00:00', '2026-01-10 13:00:00', 0) AS fee_5hr;

-- Fee for 13 hours same day (Car = 300.00, Whole Day)
-- SELECT fn_GetParkingType('2026-01-10 07:00:00', '2026-01-10 20:00:00') AS type_13hr_same_day,
--        fn_GetPenalty('Car', '2026-01-10 07:00:00', '2026-01-10 20:00:00') AS penalty_13hr_same_day,
--        fn_CalculateParkingFee('Car', '2026-01-10 07:00:00', '2026-01-10 20:00:00', 0) AS fee_13hr_same_day;

-- Fee for 13 hours crossing midnight (Car = 400.00 + 200.00 penalty = 600.00, Overnight)
-- SELECT fn_GetParkingType('2026-01-10 14:00:00', '2026-01-11 03:00:00') AS type_13hr_overnight,
--        fn_GetPenalty('Car', '2026-01-10 14:00:00', '2026-01-11 03:00:00') AS penalty_13hr_overnight,
--        fn_CalculateParkingFee('Car', '2026-01-10 14:00:00', '2026-01-11 03:00:00', 0) AS fee_13hr_overnight;

-- Fee for an active subscriber (always 0.00, no penalty)
-- SELECT fn_CalculateParkingFee('Car', '2026-01-10 14:00:00', '2026-01-11 03:00:00', 1) AS fee_subscriber;

-- Area summary and exit receipt test
-- CALL sp_get_area_summary();
-- CALL sp_ProcessVehicleExit('NON-4444');
