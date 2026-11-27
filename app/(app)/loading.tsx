// Shown while the next page in the app shell is rendering on the server, so a
// tap on the nav or a card gets an immediate response. Header and nav stay put.
export default function Loading() {
  return (
    <main className="flex flex-1 items-center justify-center bg-hallway px-6 py-10">
      <p role="status" className="text-sm text-ink/60 motion-safe:animate-pulse">
        Loading…
      </p>
    </main>
  );
}
