import { ImageResponse } from "next/og";
import { brand } from "@/lib/brand";

export const runtime = "edge";
export const size = { width: 32, height: 32 };
export const contentType = "image/png";

export default function Icon() {
  return new ImageResponse(
    (
      <div
        style={{
          width: "100%",
          height: "100%",
          display: "flex",
          alignItems: "center",
          justifyContent: "center",
          background: brand.accent,
          color: brand.accentForeground,
          borderRadius: 6,
          fontSize: 14,
          fontWeight: 700,
        }}
      >
        {brand.monogram}
      </div>
    ),
    { ...size },
  );
}
