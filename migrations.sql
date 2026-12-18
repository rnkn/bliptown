-- 1 up
CREATE TABLE users (
	username TEXT NOT NULL,
	email TEXT DEFAULT NULL,
	pending_email TEXT DEFAULT NULL,
	customer_id TEXT DEFAULT NULL,
	created_at TEXT NOT NULL DEFAULT (datetime())
);
CREATE UNIQUE INDEX username_index ON users(username);
CREATE TABLE subscriptions (
	subscription_id TEXT NOT NULL,
	customer_id TEXT NOT NULL REFERENCES users(customer_id),
	status TEXT NOT NULL,
	scheduled_change_at TEXT DEFAULT NULL,
	scheduled_change_action TEXT DEFAULT NULL,
	updated_at TEXT NOT NULL DEFAULT (datetime())
);
CREATE TABLE login_tokens (
	token TEXT,
	username TEXT,
	custom_domain TEXT,
	created_at TEXT NOT NULL DEFAULT (datetime())
);
-- Local Variables:
-- sql-product: sqlite
-- End:
