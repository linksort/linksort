import {
  addRecent,
  clearRecents,
  getRecents,
  removeRecent,
  RECENT_FOLDER,
  RECENT_LINK,
} from "../recents";

const folder = { type: RECENT_FOLDER, id: "1" };
const link = { type: RECENT_LINK, id: "1", title: "Sourdough" };

beforeEach(() => window.localStorage.clear());

describe("recents", () => {
  it("lists the newest first, each once", () => {
    addRecent("sam", folder);
    addRecent("sam", link);
    addRecent("sam", folder);
    expect(getRecents("sam")).toEqual([folder, link]);
  });

  it("forgets the oldest past ten", () => {
    for (let i = 0; i < 12; i++) {
      addRecent("sam", { type: RECENT_LINK, id: `${i}` });
    }
    expect(getRecents("sam")).toHaveLength(10);
    expect(getRecents("sam")[0].id).toBe("11");
  });

  it("never shows one account's recents to another", () => {
    addRecent("sam", link);
    expect(getRecents("alex")).toEqual([]);
    addRecent("alex", folder);
    expect(getRecents("sam")).toEqual([]);
  });

  it("removes and clears", () => {
    addRecent("sam", folder);
    addRecent("sam", link);
    removeRecent("sam", { type: RECENT_LINK, id: "1" });
    expect(getRecents("sam")).toEqual([folder]);
    clearRecents();
    expect(getRecents("sam")).toEqual([]);
  });

  it("ignores stored text it can't read", () => {
    window.localStorage.setItem("recents", "{nope");
    expect(getRecents("sam")).toEqual([]);
  });
});
