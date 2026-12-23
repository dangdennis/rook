## Keep rook-auth's logins and failure counts in PostgreSQL.
package
	[PostgresAuth]
	{
		auth: "../rook-auth/main.roc",
		http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
		pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-f469251/7rhu4DkuMb9V6ToFvQfHM9cpXhQQuXz9EKGkdC8qZGKo.tar.zst",
		rook: "../rook/main.roc",
		sql: "../rook-sql/main.roc",
	}
