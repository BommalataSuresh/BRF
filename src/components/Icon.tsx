import {
  Bell, BookOpen, Building2, CarFront, CalendarDays, ChevronLeft, CircleAlert, CreditCard, Ellipsis, House,
  Info, LayoutGrid, Lock, Megaphone, MessageCircle, Nfc, Phone, Plus, QrCode, Search, Settings,
  ShieldCheck, TriangleAlert, User, Users, WashingMachine, Wrench, List, Mail, LogOut, Check,
} from "lucide-react";

const ICONS = {
  home: House, laundry: WashingMachine, community: Users, messages: MessageCircle, people: BookOpen,
  parking: CarFront, fees: CreditCard, information: Info, settings: Settings, bell: Bell, search: Search, calendar: CalendarDays,
  megaphone: Megaphone, warning: TriangleAlert, phone: Phone, dashboard: LayoutGrid, qr: QrCode, more: Ellipsis,
  shield: ShieldCheck, wrench: Wrench, log: List, lock: Lock, nfc: Nfc, back: ChevronLeft, plus: Plus,
  book: BookOpen, building: Building2, user: User, alert: CircleAlert, mail: Mail, logout: LogOut, check: Check,
} as const;

export type IconName = keyof typeof ICONS;

export function Icon({ name, size = 18, className, label }: { name: IconName | string; size?: number; className?: string; label?: string }) {
  const C = ICONS[name as IconName] ?? Info;
  return <C width={size} height={size} strokeWidth={1.8} className={className} aria-hidden={label ? undefined : true} aria-label={label} />;
}
