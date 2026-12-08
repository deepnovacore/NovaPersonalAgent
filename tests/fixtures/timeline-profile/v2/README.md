# Timeline / Profile V2 public fixture

A small, fully fictional regression set for fact extraction across time. Every person, pet, place and event here was
invented for this fixture; nothing is derived from any real dataset.

- `conversations/life_facts.json`: 14 expected facts. Four change chains (breakfast, commute, pets, guitar class) and
  two corrections (allergy, a sibling's school year) use `status: changed|corrected` with `replaced_by`; the newer
  fact is `current`. Two facts are stable.
- `conversations/life-conversations.jsonl`: 12 short conversations that state, change and correct those facts in
  date order (`facts` lists the ids each one touches).

Both files use the same schema as the private experiment dataset, so `runtime/scripts/live/experiment-facts.mjs`
can score them. That script only reads datasets outside the repository: copy this directory to a scratch folder first,
then run it with `--dataset <copy> --only life`. A good run recalls every `current` fact, and no replaced or corrected
fact stays active.
