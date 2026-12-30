import { flattenTree, parseAddress, rankItems } from "../switcher";

describe("flattenTree", () => {
  it("lists nodes depth first with the names above them", () => {
    const tree = {
      name: "root",
      children: [
        { name: "Travel", children: [{ name: "Japan", children: [] }] },
        { name: "Home", children: [] },
      ],
    };
    expect(flattenTree(tree).map((n) => [n.name, n.parents])).toEqual([
      ["Travel", []],
      ["Japan", ["Travel"]],
      ["Home", []],
    ]);
  });

  it("copes with a tree that isn't loaded", () => {
    expect(flattenTree(undefined)).toEqual([]);
  });
});

describe("parseAddress", () => {
  it.each([
    ["https://example.com/a?b=c", "https://example.com/a?b=c"],
    [" http://localhost:8080 ", "http://localhost:8080"],
    ["example.com/a", "https://example.com/a"],
    ["node.js", "https://node.js"],
  ])("reads %p", (text, address) => {
    expect(parseAddress(text)).toBe(address);
  });

  it.each(["", "https://", "bread", "two words.com", "javascript:alert(1)"])(
    "doesn't take %p for an address",
    (text) => {
      expect(parseAddress(text)).toBe(null);
    }
  );
});

describe("rankItems", () => {
  const labels = (matches) => matches.map((match) => match.item.label);

  it("puts names that start with the query first", () => {
    const items = [
      { label: "Rebate forms" },
      { label: "Sour bakes" },
      { label: "Baking" },
      { label: "Travel" },
    ];
    expect(labels(rankItems(items, "ba"))).toEqual([
      "Baking",
      "Sour bakes",
      "Rebate forms",
    ]);
  });

  it("finds an item through its parents and keywords", () => {
    const items = [
      { label: "Baking", parents: ["Recipes"] },
      { label: "New link…", keywords: "add save" },
    ];
    expect(labels(rankItems(items, "rec bak"))).toEqual(["Baking"]);
    expect(labels(rankItems(items, "save"))).toEqual(["New link…"]);
  });

  it("keeps to the limit", () => {
    const items = [{ label: "a1" }, { label: "a2" }, { label: "a3" }];
    expect(labels(rankItems(items, "a", 2))).toEqual(["a1", "a2"]);
  });
});
