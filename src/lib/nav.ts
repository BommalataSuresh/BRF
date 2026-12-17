import type { AdminSection } from "@/lib/types";

/** Resident navigation: 8 sections; most are one page, Laundry and Contacts have tabs. Labels are keys under "nav". */
export const SECTIONS = [
  { id: "home", icon: "home", pages: [["/", "dashboard"]] },
  { id: "laundry", icon: "laundry", pages: [["/laundry/book", "book"], ["/laundry/bookings", "myBookings"], ["/laundry/machines", "machineStatus"], ["/laundry/check-in", "scanQr"]] },
  { id: "community", icon: "megaphone", pages: [["/community", "notices"]] },
  { id: "messages", icon: "messages", pages: [["/messages", "chatRoom"]] },
  { id: "parking", icon: "parking", pages: [["/parking", "parking"]] },
  { id: "people", icon: "people", pages: [["/people", "contacts"], ["/people/residents", "residents"]] },
  { id: "fees", icon: "fees", pages: [["/fees", "monthlyFee"]] },
  { id: "information", icon: "information", pages: [["/information", "rules"]] },
  { id: "settings", icon: "settings", pages: [["/settings", "language"]] },
] as const;

export type SectionId = (typeof SECTIONS)[number]["id"];

export function sectionForPath(path: string): SectionId {
  if (path === "/" || path.startsWith("/home")) return "home";
  const s = SECTIONS.find((x) => x.id !== "home" && x.pages.some(([href]) => path === href || path.startsWith(href + "/")));
  return s?.id ?? "home";
}

/** Admin navigation: 6 menu items. An item is shown when the admin has at least one of its permissions. */
export const ADMIN_NAV: { id: string; href: string; icon: string; sections: AdminSection[] }[] = [
  { id: "dashboard", href: "/admin", icon: "dashboard", sections: ["dashboard"] },
  { id: "residents", href: "/admin/residents", icon: "people", sections: ["residents"] },
  { id: "laundry", href: "/admin/laundry", icon: "laundry", sections: ["laundry", "machines"] },
  { id: "community", href: "/admin/community", icon: "megaphone", sections: ["community", "contacts"] },
  { id: "messages", href: "/admin/messages", icon: "messages", sections: ["messages"] },
  { id: "parking", href: "/admin/parking", icon: "parking", sections: ["parking"] },
  { id: "settings", href: "/admin/settings", icon: "settings", sections: ["fees", "notifications", "system"] },
];
