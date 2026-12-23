import rook.Slug

Phrases :: [].{
	Phrase : { vi : Str, en : Str }

	Chapter : { slug : Slug, title : Str, intro : Str, phrases : List(Phrase) }

	chapters : List(Chapter)
	chapters = [
		{
			slug: "at-the-table",
			title: "At the table",
			intro: "A few things to say when eating with family.",
			phrases: [
				{ vi: "Con mời cả nhà ăn cơm.", en: "An invitation for everyone to start eating." },
				{ vi: "Món này ngon quá!", en: "This dish is so good!" },
				{ vi: "Cho con xin thêm chút nước mắm.", en: "Could I have a little more fish sauce?" },
			],
		},
		{
			slug: "with-grandpa",
			title: "With Grandpa",
			intro: "Use ông for Grandpa and con for yourself in these Southern Vietnamese examples.",
			phrases: [
				{ vi: "Dạo này ông có khỏe không?", en: "How have you been feeling lately, Grandpa?" },
				{ vi: "Hồi nhỏ ông thích chơi gì?", en: "What did you like to play when you were little?" },
				{ vi: "Ông kể tiếp đi, con đang nghe.", en: "Keep going, Grandpa. I’m listening." },
			],
		},
	]

	find = |slug| chapters.keep_if(|chapter| chapter.slug == slug).first()
}
