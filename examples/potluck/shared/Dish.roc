import rook.Validate

## A dish someone brings, and the rules both sides hold it to.
Dish :: [].{

	Saved : { id : I64, cook : Str, name : Str, serves : I64 }

	New : { cook : Str, name : Str, serves : I64 }

	## Field names with what is wrong, as the form shows them and as a 422 lists them.
	Errors : List((Str, Str))

	max_serves : I64
	max_serves = 50

	## The browser calls this before it sends, and the server before it saves.
	check : Dish.New -> Try(Dish.New, Dish.Errors)
	check = |raw| {
		dish = { cook: raw.cook.trim(), name: raw.name.trim(), serves: raw.serves }
		errors =
			text_errors("cook", dish.cook)
				.concat(text_errors("name", dish.name))
				.concat(if (dish.serves < 1 or dish.serves > max_serves) [("serves", "must be from 1 to ${max_serves.to_str()}")] else [])
		if (errors.is_empty()) Ok(dish) else Err(errors)
	}

	total : List(Dish.Saved) -> I64
	total = |dishes| dishes.fold(0, |sum, dish| sum + dish.serves)
}

text_errors : Str, Str -> Dish.Errors
text_errors = |field, value|
	if value.is_empty() {
		[(field, "is required")]
	} else {
		Validate.field(field, Validate.max_length(value, 60))
	}

expect Dish.check({ cook: " Ada ", name: "Dal", serves: 4 }) == Ok({ cook: "Ada", name: "Dal", serves: 4 })
expect Dish.check({ cook: "", name: "Dal", serves: 0 }) == Err([("cook", "is required"), ("serves", "must be from 1 to 50")])
expect Dish.total([{ id: 1, cook: "Ada", name: "Dal", serves: 4 }, { id: 2, cook: "Bo", name: "Pie", serves: 6 }]) == 10
