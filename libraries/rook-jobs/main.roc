## Durable background jobs on SQLite, worked inside the Rook web server.
package
	[Jobs, Ledger, Runner, Workflow]
	{
		http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
		pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-6ad3ee8/DDnuqGxAir2BspuwyXXR3UfomjSmdyjqkXda83RdQTjD.tar.zst",
		plan: "plan/main.roc",
		rook: "../rook/main.roc",
		sql: "../rook-sql/main.roc",
		tables: "tables/main.roc",
	}
