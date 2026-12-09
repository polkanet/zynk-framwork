(function () {
  var links = document.querySelectorAll('.docs-side a[href^="#"]');
  if (links.length) {
    var sections = Array.prototype.map.call(links, function (link) {
      return document.getElementById(link.getAttribute('href').slice(1));
    });
    var mark = function () {
      var current = -1;
      for (var i = 0; i < sections.length; i++) {
        if (sections[i] && sections[i].getBoundingClientRect().top <= 140) current = i;
      }
      links.forEach(function (link, i) {
        link.classList.toggle('current', i === current);
      });
    };
    document.addEventListener('scroll', mark, { passive: true });
    mark();
  }

  document.querySelectorAll('.code').forEach(function (block) {
    var bar = block.querySelector('.bar');
    var code = block.querySelector('code');
    if (!bar || !code || !navigator.clipboard) return;
    var button = document.createElement('button');
    button.className = 'copy';
    button.type = 'button';
    button.textContent = 'Copy';
    button.addEventListener('click', function () {
      navigator.clipboard.writeText(code.innerText).then(function () {
        button.textContent = 'Copied';
        window.setTimeout(function () { button.textContent = 'Copy'; }, 1500);
      });
    });
    bar.appendChild(button);
  });
})();

