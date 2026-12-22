{{flutter_js}}
{{flutter_build_config}}

async function startOfflineAsrExample() {
  if (window.isSecureContext && "serviceWorker" in navigator) {
    try {
      const serviceWorker = navigator.serviceWorker;
      await serviceWorker.register(new URL("offline_sw.js", document.baseURI));
      if (!serviceWorker.controller) {
        await new Promise((resolve) => {
          const finish = () => {
            clearTimeout(timer);
            serviceWorker.removeEventListener("controllerchange", finish);
            resolve();
          };
          const timer = setTimeout(finish, 1500);
          serviceWorker.addEventListener("controllerchange", finish, {once: true});
          if (serviceWorker.controller) finish();
        });
      }
    } catch (error) {
      console.warn("Offline reopening is not available in this browser session.", error);
    }
  }

  await _flutter.loader.load({
    config: {
      fontFallbackBaseUrl: new URL("assets/fonts/fallback/", document.baseURI).href,
    },
  });
}

startOfflineAsrExample();
