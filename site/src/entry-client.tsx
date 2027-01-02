import { createRoot, hydrateRoot } from "react-dom/client";
import { App } from "./App";
import "./site.css";

const root = document.getElementById("app")!;
// Built, the page is already there as HTML. In the dev server it is empty.
if (root.firstElementChild) hydrateRoot(root, <App />);
else createRoot(root).render(<App />);
