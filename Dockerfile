FROM mcr.microsoft.com/dotnet/sdk:10.0 AS build
WORKDIR /src

COPY Webfront.Net10.slnx ./
COPY src/Webfront.Net10/Webfront.Net10.csproj src/Webfront.Net10/
RUN dotnet restore src/Webfront.Net10/Webfront.Net10.csproj

COPY src/Webfront.Net10/ src/Webfront.Net10/
RUN dotnet publish src/Webfront.Net10/Webfront.Net10.csproj -c Release --no-self-contained -o /app/publish

FROM mcr.microsoft.com/dotnet/aspnet:10.0 AS runtime
WORKDIR /app

COPY --from=build /app/publish .

ENV ASPNETCORE_HTTP_PORTS=8080
EXPOSE 8080

ENTRYPOINT ["dotnet", "Webfront.Net10.dll"]
