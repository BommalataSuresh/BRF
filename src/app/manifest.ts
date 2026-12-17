import type { MetadataRoute } from "next";

export default function manifest(): MetadataRoute.Manifest {
  return {
    name: "Resident Hub",
    short_name: "Resident Hub",
    description: "Laundry booking, chat, notices and parking for housing associations",
    start_url: "/",
    display: "standalone",
    background_color: "#F8F9FA",
    theme_color: "#5B3FA0",
    icons: [
      { src: "/icons/icon-192.png", sizes: "192x192", type: "image/png" },
      { src: "/icons/icon-512.png", sizes: "512x512", type: "image/png" },
      { src: "/icons/icon-512.png", sizes: "512x512", type: "image/png", purpose: "maskable" },
    ],
  };
}
