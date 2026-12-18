$ErrorActionPreference = 'Stop'
# ttfunk 1.7 supports the PDF extractor without a native bigdecimal downgrade on Ruby 4.
foreach ($dependency in @(@('ttfunk', '1.7.0'), @('pdf-reader', '2.16.0'))) {
    & ruby -e 'exit(Gem::Specification.find_all_by_name(ARGV[0], ARGV[1]).empty? ? 1 : 0)' $dependency[0] $dependency[1]
    if ($LASTEXITCODE -ne 0) {
        & gem install $dependency[0] --version $dependency[1] --conservative --no-document
        if ($LASTEXITCODE -ne 0) { throw "Falha ao instalar $($dependency[0])." }
    }
}
