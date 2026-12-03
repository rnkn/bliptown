const trackEvents = ['pointermove', 'keydown', 'touchstart'];
const trackUrl = document.querySelector('#analytics')?.dataset.trackUrl;

let tracked = false;

function track() {
    if (tracked) return;
    tracked = true;
    navigator.sendBeacon(trackUrl);
    for (const e of trackEvents) window.removeEventListener(e, track);
}

if (trackUrl) {
    for (const e of trackEvents) window.addEventListener(e, track);
}

const nav = document.querySelector('nav');
const key = 'nav-scroll-pos';

document.addEventListener('DOMContentLoaded', (e) => {
    const saved = localStorage.getItem(key);
    if (saved) {
        const { top = 0 } = JSON.parse(saved);
        nav.scrollTop = top;
    }
});

nav.addEventListener('click', (e) => {
    localStorage.setItem(key, JSON.stringify({
        top: nav.scrollTop,
    }));
});

window.addEventListener('pagehide', (e) => {
    localStorage.setItem(key, JSON.stringify({
        top: nav.scrollTop,
    }));
});

document.querySelectorAll('.js-clipboard pre').forEach((pre) => {
    const button = document.createElement('button');
    button.type = 'button';
    button.textContent = 'Copy';
    pre.appendChild(button);

    button.addEventListener('click', async () => {
        const clone = pre.cloneNode(true);
        clone.querySelector('button')?.remove();
        try {
            await navigator.clipboard.writeText(clone.innerText);
            button.textContent = 'Copied';
        } catch (e) {
            console.error('Clipboard copy failed:', e);
        }
    });

	pre.addEventListener('mouseenter', () => {
        button.textContent = 'Copy';
    });
});

const paddleButton = document.querySelector('button#paddle');

paddleButton?.addEventListener('click', (e) => {
	Paddle.Checkout.open({
		items: [
			{
				priceId: paddleButton.dataset.priceId,
				quantity: 1,
			}
		],
		customer: {
			email: paddleButton.dataset.customerEmail,
		},
		settings: {
			allowLogout: false
		},
    });
});

const uploadForm = document.querySelector('#upload');

uploadForm?.addEventListener('submit', (e) => {
    const files = uploadForm.querySelector('input[type=file]');
    if (!files.files.length) return;

    e.preventDefault();
    const progress = uploadForm.querySelector('progress');
    progress.hidden = false;

    const xhr = new XMLHttpRequest();
    xhr.open(uploadForm.method, uploadForm.action);
    xhr.upload.addEventListener('progress', (e) => {
        if (e.lengthComputable) progress.value = e.loaded / e.total;
    });
    xhr.addEventListener('load', () => {
        window.location.href = xhr.responseURL;
    });
    xhr.send(new FormData(uploadForm));
});
